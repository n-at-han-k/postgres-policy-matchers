# frozen_string_literal: true

require "arel"

module Rls
  def self.call(&block)
    Context.new.tap { |ctx| ctx.instance_eval(&block) }
  end

  # -----------------------------------------------------------
  # Top-level context
  # -----------------------------------------------------------

  class Context
    attr_reader :grants

    def initialize
      @grants = []
    end

    def allow(role)
      Grant.new(self, role).tap { |g| @grants << g }
    end

    def jwt(claim, cast: nil)
      JwtClaim.new(claim, cast: cast)
    end

    def to_sql
      grants.flat_map(&:to_sql)
    end

    def to_drop_sql
      grants.flat_map(&:to_drop_sql)
    end
  end

  # -----------------------------------------------------------
  # Grant — collects roles, binds to a scope
  # -----------------------------------------------------------

  class Grant
    attr_reader :context, :roles, :scope, :constraints

    def initialize(context, role)
      @context     = context
      @roles       = [role.to_s]
      @scope       = nil
      @constraints = nil
    end

    def or(role)
      @roles << role.to_s
      self
    end

    def to(scope)
      @scope = scope
      self
    end

    def but(&block)
      @constraints = ConstraintContext.new(@scope.table_name).tap { |c|
        c.instance_eval(&block)
      }
      self
    end

    def to_sql
      roles.map { |role|
        name = [@scope.table_name, role, @scope.command].join("_")
        lines = [
          "CREATE POLICY #{name} ON #{@scope.table_name}",
          "  FOR #{@scope.command.to_s.upcase}",
          "  TO #{role}",
          "  USING (#{using_clause})"
        ]
        lines.join("\n")
      }
    end

    def to_drop_sql
      roles.map { |role|
        name = [@scope.table_name, role, @scope.command].join("_")
        "DROP POLICY IF EXISTS #{name} ON #{@scope.table_name}"
      }
    end

    private

    def using_clause
      constraints ? constraints.to_sql : "TRUE"
    end
  end

  # -----------------------------------------------------------
  # Scope — table + command pair
  # -----------------------------------------------------------

  class Scope
    attr_reader :table_name, :command

    def initialize(table_name, command)
      @table_name = table_name.to_s
      @command    = command
    end
  end

  # Free functions that return Scope objects
  module Commands
    def select(table)  = Scope.new(table, :select)
    def insert(table)  = Scope.new(table, :insert)
    def update(table)  = Scope.new(table, :update)
    def delete(table)  = Scope.new(table, :delete)
  end

  class Context; include Commands; end
  class Grant;   include Commands; end

  # -----------------------------------------------------------
  # ConstraintContext — the block after .but
  # -----------------------------------------------------------

  class ConstraintContext
    attr_reader :conditions

    def initialize(parent_table)
      @parent_table = parent_table
      @parent_arel  = Arel::Table.new(parent_table)
      @conditions   = []
    end

    def jwt(claim, cast: nil)
      JwtClaim.new(claim, cast: cast)
    end

    def with(assoc_table, foreign_key: nil, primary_key: :id, &block)
      arel = Arel::Table.new(assoc_table)
      fk   = foreign_key || infer_fk(@parent_table)

      inner = InnerContext.new(arel)
      inner.instance_eval(&block)

      join_cond = Condition.new(arel[fk].eq(@parent_arel[primary_key]))
      combined  = inner.conditions.reduce(join_cond) { |acc, c| acc & c }

      subquery = arel
        .project(Arel.sql("1"))
        .where(combined.to_arel)

      @conditions << Condition.new(Arel::Nodes::Exists.new(subquery))
    end

    def require(column)
      PolicyTarget.new(self, column)
    end

    def push_condition(condition)
      @conditions << condition
    end

    def to_sql
      conditions.reduce { |acc, c| acc & c }.to_sql
    end

    private

    def infer_fk(table_name)
      table_name.to_s
        .sub(/ies\z/, "y")
        .sub(/ses\z/, "s")
        .sub(/s\z/, "")
        .then { |s| :"#{s}_id" }
    end
  end

  # -----------------------------------------------------------
  # InnerContext — inside a with() block
  # -----------------------------------------------------------

  class InnerContext
    attr_reader :arel_table, :conditions

    def initialize(arel_table)
      @arel_table = arel_table
      @conditions = []
    end

    def require(column)
      PolicyTarget.new(self, column)
    end

    def push_condition(condition)
      @conditions << condition
    end

    def resolve_column(column)
      @arel_table[column]
    end
  end

  # Also let ConstraintContext resolve columns from parent table
  class ConstraintContext
    def resolve_column(column)
      @parent_arel[column]
    end
  end

  # -----------------------------------------------------------
  # PolicyTarget — the require(x) wrapper (like RSpec's expect)
  # -----------------------------------------------------------

  class PolicyTarget
    def initialize(context, column)
      @context = context
      @column  = column
    end

    def to(matcher)
      arel_col = @context.resolve_column(@column)
      @context.push_condition(matcher.resolve(arel_col))
    end
  end

  # -----------------------------------------------------------
  # Matchers — composable objects that compile to Arel
  # -----------------------------------------------------------

  module Matchers
    def eq(value)
      EqMatcher.new(value)
    end

    def not_eq(value)
      NotEqMatcher.new(value)
    end

    def be_within(duration)
      WithinMatcher.new(duration)
    end

    def be_present
      PresentMatcher.new
    end

    def be_blank
      BlankMatcher.new
    end

    def be_in(*values)
      InMatcher.new(values.flatten)
    end
  end

  class EqMatcher
    def initialize(value) = @value = value
    def resolve(column)   = Condition.new(column.eq(arel_value))
    private
    def arel_value
      @value.respond_to?(:to_arel) ? @value.to_arel : @value
    end
  end

  class NotEqMatcher
    def initialize(value) = @value = value
    def resolve(column)   = Condition.new(column.not_eq(arel_value))
    private
    def arel_value
      @value.respond_to?(:to_arel) ? @value.to_arel : @value
    end
  end

  class WithinMatcher
    def initialize(duration) = @duration = duration
    def resolve(column)
      interval = Interval.from(@duration)
      Condition.new(column.gteq(Arel.sql("now() - interval '#{interval}'")))
    end
  end

  class PresentMatcher
    def resolve(column) = Condition.new(column.not_eq(nil))
  end

  class BlankMatcher
    def resolve(column) = Condition.new(column.eq(nil))
  end

  class InMatcher
    def initialize(values) = @values = values
    def resolve(column)
      resolved = @values.map { |v| v.respond_to?(:to_arel) ? v.to_arel : v }
      Condition.new(column.in(resolved))
    end
  end

  # Include matchers everywhere they're needed
  class InnerContext;      include Matchers; end
  class ConstraintContext; include Matchers; end
  class Context;           include Matchers; end

  # -----------------------------------------------------------
  # Condition — composable AND / OR / NOT
  # -----------------------------------------------------------

  class Condition
    attr_reader :arel_node

    def initialize(arel_node) = @arel_node = arel_node

    def &(other)  = self.class.new(arel_node.and(other.arel_node))
    def |(other)  = self.class.new(Arel::Nodes::Or.new(arel_node, other.arel_node))
    def ~         = self.class.new(Arel::Nodes::Not.new(arel_node))
    def to_arel   = arel_node
    def to_sql    = arel_node.to_sql
  end

  # -----------------------------------------------------------
  # JwtClaim — PostgREST JWT accessor
  # -----------------------------------------------------------

  class JwtClaim
    SETTING = "request.jwt.claims"

    def initialize(claim, cast: nil)
      @claim = claim.to_s
      @cast  = cast
    end

    def to_arel
      Arel.sql(to_fragment)
    end

    def to_fragment
      base = "current_setting('#{SETTING}', true)::json->>'#{@claim}'"
      @cast ? "(#{base})::#{@cast}" : base
    end
  end

  # -----------------------------------------------------------
  # Interval — duration to Postgres interval string
  # -----------------------------------------------------------

  module Interval
    module_function

    def from(duration)
      case duration
      when ->(d) { d.respond_to?(:parts) }
        duration.parts.map { |unit, n| "#{n} #{unit}" }.join(" ")
      when Hash
        duration.map { |unit, n| "#{n} #{unit}" }.join(" ")
      when Numeric
        "#{duration.to_i} seconds"
      when String
        duration
      end
    end
  end
end
