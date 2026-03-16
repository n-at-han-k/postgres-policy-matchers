# frozen_string_literal: true

begin
  require "active_record"
rescue LoadError
  require "bundler/inline"
  gemfile do
    source "https://rubygems.org"
    gem "activerecord", "~> 7.0"
    gem "sqlite3", "~> 1.6"
  end
  require "active_record"
end
require "active_support/core_ext/numeric/time"
require_relative "rls"

# Arel needs an adapter for .to_sql — sqlite works fine for SQL generation
ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")

# -------------------------------------------------------
# Define the JWT user outside the block — reusable
# -------------------------------------------------------

user = Rls::JwtClaim.new(:user_id, cast: :integer)

# -------------------------------------------------------
# Your exact authorization scenario
# -------------------------------------------------------

result = Rls.call do
  allow(:admin).to select(:jobs)

  allow(:engineer).to(select(:jobs)).but {
    with(:job_assignments) {
      require(:user_id).to eq(user)
      require(:assigned_at).to be_within(30.days)
    }
  }
end

puts "=" * 60
puts "GENERATED SQL"
puts "=" * 60
puts

result.to_sql.each { |sql|
  puts sql
  puts
}

puts "-" * 60
puts "DROP STATEMENTS"
puts "-" * 60
puts

result.to_drop_sql.each { |sql| puts sql }

# -------------------------------------------------------
# Simpler policy — admin with no constraints
# -------------------------------------------------------

puts
puts "=" * 60
puts "SIMPLE ADMIN-ONLY POLICY"
puts "=" * 60
puts

simple = Rls.call do
  allow(:admin).to select(:invoices)
end

simple.to_sql.each { |sql| puts sql; puts }

# -------------------------------------------------------
# Multiple grants in one block
# -------------------------------------------------------

puts "=" * 60
puts "MULTIPLE GRANTS"
puts "=" * 60
puts

multi = Rls.call do
  allow(:admin).to select(:documents)

  allow(:viewer).to(select(:documents)).but {
    require(:published).to eq(true)
  }

  allow(:author).to(update(:documents)).but {
    require(:owner_id).to eq(jwt(:user_id, cast: :integer))
  }
end

multi.to_sql.each { |sql| puts sql; puts }
