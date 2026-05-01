# postgres-policy-matchers

[![Ask DeepWiki](https://deepwiki.com/badge.svg)](https://deepwiki.com/n-at-han-k/postgres-policy-matchers)

A Ruby DSL for generating Postgres Row-Level Security (RLS) policies using RSpec-like matcher syntax. Produces ready-to-execute `CREATE POLICY` and `DROP POLICY` SQL statements, with first-class support for PostgREST JWT claims.

## Usage

```ruby
require "active_support/core_ext/numeric/time"
require_relative "rls"

user = Rls::JwtClaim.new(:user_id, cast: :integer)

result = Rls.call do
  allow(:admin).to select(:jobs)

  allow(:engineer).to(select(:jobs)).but {
    with(:job_assignments) {
      require(:user_id).to eq(user)
      require(:assigned_at).to be_within(30.days)
    }
  }
end

result.to_sql.each { |sql| puts sql }
```

Output:

```sql
CREATE POLICY jobs_admin_select ON jobs
  FOR SELECT
  TO admin
  USING (TRUE)

CREATE POLICY jobs_engineer_select ON jobs
  FOR SELECT
  TO engineer
  USING (EXISTS ((SELECT 1 FROM "job_assignments" WHERE "job_assignments"."job_id" = "jobs"."id" AND "job_assignments"."user_id" = (current_setting('request.jwt.claims', true)::json->>'user_id')::integer AND "job_assignments"."assigned_at" >= now() - interval '30 days')))
```

Drop statements are also available:

```ruby
result.to_drop_sql.each { |sql| puts sql }
```

```sql
DROP POLICY IF EXISTS jobs_admin_select ON jobs
DROP POLICY IF EXISTS jobs_engineer_select ON jobs
```

## DSL Reference

### Roles and commands

`allow(role)` begins a grant. Chain `.to` with a command to specify what the role can do:

```ruby
allow(:admin).to select(:invoices)
allow(:author).to update(:documents)
```

Available commands: `select`, `insert`, `update`, `delete`.

### Constraints

Add `.but { ... }` to attach conditions to a grant:

```ruby
allow(:viewer).to(select(:documents)).but {
  require(:published).to eq(true)
}
```

```sql
CREATE POLICY documents_viewer_select ON documents
  FOR SELECT
  TO viewer
  USING ("documents"."published" = 1)
```

### Joins with `with`

Use `with(:table)` inside a `.but` block to require a matching row in a related table. The foreign key is inferred from the parent table name:

```ruby
allow(:engineer).to(select(:jobs)).but {
  with(:job_assignments) {
    require(:user_id).to eq(user)
  }
}
```

### JWT claims

Reference PostgREST JWT claims with `jwt` or by constructing a `Rls::JwtClaim` directly:

```ruby
# Inline
require(:owner_id).to eq(jwt(:user_id, cast: :integer))

# Pre-defined
user = Rls::JwtClaim.new(:user_id, cast: :integer)
require(:owner_id).to eq(user)
```

Both produce: `(current_setting('request.jwt.claims', true)::json->>'user_id')::integer`

### Matchers

| Matcher | Description |
|---|---|
| `eq(value)` | Column equals value |
| `not_eq(value)` | Column does not equal value |
| `be_within(duration)` | Column >= `now() - interval` (uses ActiveSupport durations) |
| `be_present` | Column is not null |
| `be_blank` | Column is null |
| `be_in(*values)` | Column is in the given list |
