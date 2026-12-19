# frozen_string_literal: true

# Added by the Railway template (two-workspaces/huginn-server); not part of Huginn.
require "active_support/cache/file_store"

# In front of everything else:
# - answers Railway's healthcheck, which is plain http and would be redirected to https
# - takes the visitor's address from X-Real-IP, which Railway's edge sets itself (it replaces one
#   sent by the visitor); X-Forwarded-For ends in the edge's own addresses
# - after 10 failed sign-ins within 15 minutes, an address gets 429 until they have passed
class RailwayFront
  LIMIT = 10
  PERIOD = 900
  # Every web process sees the same counters.
  STORE = ActiveSupport::Cache::FileStore.new("/tmp/railway-limits", expires_in: PERIOD)

  def initialize(app)
    @app = app
  end

  def call(env)
    path = env["PATH_INFO"].to_s
    return [200, { "content-type" => "text/plain", "cache-control" => "no-store" }, ["ok"]] if path == "/healthz"

    visitor = begin
      IPAddr.new(env["HTTP_X_REAL_IP"].to_s.strip).to_s
    rescue IPAddr::Error
      nil
    end
    if visitor
      env["HTTP_X_FORWARDED_FOR"] = visitor
    else
      env.delete("HTTP_X_FORWARDED_FOR")
    end
    env.delete("HTTP_CLIENT_IP")
    env.delete("HTTP_FORWARDED")
    return @app.call(env) unless guarded?(env, path)

    key = "#{visitor || 'unknown'}/#{Time.now.to_i / PERIOD}"
    if STORE.increment(key, 1, expires_in: PERIOD).to_i > LIMIT
      return [429, { "content-type" => "text/plain; charset=utf-8", "retry-after" => (PERIOD - (Time.now.to_i % PERIOD)).to_s },
              ["Too many attempts from your address. Try again in 15 minutes.\n"]]
    end
    status, headers, body = @app.call(env)
    # A redirect is a successful sign-in: it doesn't count.
    STORE.decrement(key, 1, expires_in: PERIOD) if path.include?("sign_in") && [302, 303].include?(status.to_i)
    [status, headers, body]
  end

  private

  # Sign-in, sign-up (it tests the invitation code), forgotten password and unlock requests.
  def guarded?(env, path)
    env["REQUEST_METHOD"] == "POST" &&
      path.squeeze("/").sub(%r{/+\z}, "").sub(/\.\w+\z/, "").match?(%r{\A/users(/(sign_in|password|unlock|confirmation))?\z})
  end
end
Rails.application.config.middleware.insert_before 0, RailwayFront

# Browsers remember "https only" for this host alone, not for every subdomain of a custom domain.
Rails.application.config.ssl_options = { hsts: { subdomains: false } }

# Huginn turns on Ruby's compiler; in a small container its memory is worth more than its speed.
Rails.application.config.yjit = false if ENV["RAILWAY_SMALL"] == "1"

# At "info" every request is logged with its full path, and a webhook's path holds its secret.
Rails.application.config.after_initialize do
  Rails.logger.level = Logger.const_get((ENV["RAILS_LOG_LEVEL"].presence || "warn").upcase)
end

# Without SMTP_SERVER an Email Agent fails with a message its owner can read in the agent's log
# (upstream would try Gmail for a minute), and account mail is dropped.
class RailwayNoDelivery
  def initialize(settings)
    @settings = settings
  end

  def deliver!(mail)
    if mail.delivery_handler == SystemMailer
      raise "No email is sent: SMTP_SERVER isn't set on Railway. See the template's README."
    end

    Rails.logger.warn("railway: an account e-mail wasn't sent, because SMTP_SERVER isn't set")
  end
end
if ENV["SMTP_SERVER"].blank?
  Rails.application.config.action_mailer.delivery_method = :railway_none
  ActiveSupport.on_load(:action_mailer) do
    add_delivery_method :railway_none, RailwayNoDelivery
    self.delivery_method = :railway_none
  end
end
