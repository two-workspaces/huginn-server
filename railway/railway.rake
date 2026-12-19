# frozen_string_literal: true

require "bcrypt"

# One boot step for Railway: create or migrate the tables, and make sure an administrator exists
# before anything listens. Every migration is its own transaction, and so are the administrator
# and their example agents: a first boot that is stopped half-way goes on where it was.
namespace :railway do
  task setup: :environment do
    Rake::Task["db:migrate"].invoke
    ActiveRecord::Base.descendants.each { |model| model.reset_column_information unless model.abstract_class? }

    password = ENV["SEED_PASSWORD"].to_s
    db = ActiveRecord::Base.connection
    db.execute("CREATE TABLE IF NOT EXISTS railway_state (name text PRIMARY KEY, value text NOT NULL)")
    applied = db.select_value("SELECT value FROM railway_state WHERE name = 'seed_password'")

    ActiveRecord::Base.transaction do
      if !User.exists?
        admin = build_admin(password)
        admin.save!
        DefaultScenarioImporter.seed(admin)
        puts "railway: created the administrator #{admin.username} (password: SEED_PASSWORD)"
      elsif applied && !password.empty? && !same?(applied, password)
        admin = User.find_by(username: ENV["SEED_USERNAME"].to_s) || User.where(admin: true).order(:id).first
        if admin
          admin.password = admin.password_confirmation = password
          admin.failed_attempts = 0
          admin.locked_at = nil
          stop_for(admin) unless admin.valid?
          admin.save!
          puts "railway: SEED_PASSWORD changed: it is the password of #{admin.username} now"
        end
      end
      unless password.empty? || (applied && same?(applied, password))
        value = db.quote(BCrypt::Password.create(password, cost: 10).to_s)
        db.execute("INSERT INTO railway_state VALUES ('seed_password', #{value}) ON CONFLICT (name) DO UPDATE SET value = #{value}")
      end
    end
  end

  def same?(digest, password)
    BCrypt::Password.new(digest) == password
  end

  def build_admin(password)
    admin = User.new(
      email: ENV["SEED_EMAIL"].presence || "admin@example.com",
      username: ENV["SEED_USERNAME"].presence || "admin",
      password: password, password_confirmation: password,
      invitation_code: User::INVITATION_CODES.first
    )
    admin.admin = true
    admin.confirmed_at = Time.now if admin.respond_to?(:confirmed_at=)
    stop_for(admin) unless admin.valid?
    admin
  end

  def stop_for(admin)
    names = { username: "SEED_USERNAME", email: "SEED_EMAIL", password: "SEED_PASSWORD" }
    # railway/entrypoint.sh shows this on its notice page
    File.write "/tmp/railway-notice", admin.errors.map { |e| "#{names.fetch(e.attribute, e.attribute)} #{e.message}" }.uniq.join("; ")
    exit 3
  end
end
