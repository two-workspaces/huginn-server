# frozen_string_literal: true

# Checks the entrypoint runs before Huginn. The first output line is the notice's title, the
# rest its text. Exit 0 fine, 1 not yet (keep trying), 2 needs a fix.
#   check.rb vars   the template's variables
#   check.rb db     Postgres answers
require "uri"

def stop(title, body, code = 2)
  puts title, body
  exit code
end

case ARGV[0]
when "vars"
  domain = ENV["DOMAIN"].to_s
  if domain.empty?
    stop "DOMAIN is empty",
         "Set DOMAIN to the address people open, without https://, or back to ${{RAILWAY_PUBLIC_DOMAIN}}.\n" \
         "If it already says that, give this service a public domain under Settings > Networking."
  end
  unless domain.match?(/\A[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:\d+)?\z/i)
    stop "DOMAIN is not a host name", "DOMAIN must be only the host name, e.g. huginn.example.com: no https:// and no path."
  end
  if ENV["APP_SECRET_TOKEN"].to_s.length < 30
    stop "APP_SECRET_TOKEN is missing or too short",
         "APP_SECRET_TOKEN signs everyone's sessions. It needs at least 30 random characters;\n" \
         "put the generated value back (a new one only signs everyone out)."
  end
  if ENV["SEED_PASSWORD"].to_s.bytesize > 72
    stop "SEED_PASSWORD is too long", "SEED_PASSWORD can't be longer than 72 bytes."
  end
  uri = begin
    URI.parse(ENV["DATABASE_URL"].to_s)
  rescue URI::InvalidURIError
    nil
  end
  unless uri && %w[postgresql postgres].include?(uri.scheme) && !uri.host.to_s.empty?
    stop "DATABASE_URL is not a Postgres address",
         "DATABASE_URL must look like postgresql://user:password@host:5432/name.\n" \
         "In the template it points at the bundled Postgres with a ${{…}} reference; put that back."
  end
  { "WEB_CONCURRENCY" => 1..16, "RAILS_MAX_THREADS" => 1..16, "SMTP_PORT" => 1..65_535,
    "DELAYED_JOB_MAX_RUNTIME" => 1..600, "AGENT_LOG_LENGTH" => 1..100_000 }.each do |name, range|
    value = ENV[name].to_s
    next if value.empty? || (value.match?(/\A\d{1,6}\z/) && range.cover?(value.to_i))

    stop "#{name} is not valid", "Set #{name} to a whole number from #{range.first} to #{range.last}, or remove it."
  end
  unless ["", "debug", "info", "warn", "error", "fatal"].include?(ENV["RAILS_LOG_LEVEL"].to_s.downcase)
    stop "RAILS_LOG_LEVEL is not valid", "Set RAILS_LOG_LEVEL to debug, info, warn, error or fatal, or remove it."
  end
  zone = ENV["TIMEZONE"].to_s
  unless zone.empty?
    Gem.paths = { "GEM_PATH" => Dir["/app/vendor/bundle/ruby/*"].join(":") }
    require "active_support"
    require "active_support/time"
    unless ActiveSupport::TimeZone[zone]
      stop "TIMEZONE is not a known time zone", "Set TIMEZONE to a name like Europe/Berlin, America/New_York or UTC."
    end
  end

when "db"
  Gem.paths = { "GEM_PATH" => Dir["/app/vendor/bundle/ruby/*"].join(":") }
  require "pg"
  uri = URI.parse(ENV.fetch("DATABASE_URL"))
  begin
    PG.connect(ENV.fetch("DATABASE_URL").sub(/\?.*\z/, ""), connect_timeout: 5).exec("SELECT 1")
  rescue PG::Error => e
    text = e.message.to_s
    if text.include?("password authentication failed")
      stop "Postgres refused the password",
           "Postgres at #{uri.host} refused the user or password in DATABASE_URL.\n" \
           "Put the template's reference back: ${{Postgres.DATABASE_URL}}.", 1
    elsif text.include?("does not exist")
      stop "the database in DATABASE_URL does not exist",
           "Postgres at #{uri.host} has no database or user with the name in DATABASE_URL.", 1
    else
      stop "Postgres is not answering",
           "Huginn can't reach Postgres at #{uri.host} (DATABASE_URL). Check that the Postgres service is running.\n" \
           "Huginn starts by itself once it answers.", 1
    end
  end
end
