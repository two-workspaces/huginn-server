# Huginn from its official single-process image, pinned, with a thin start script for Railway.
# Bump the tag to upgrade: database migrations run on the next boot.
FROM ghcr.io/huginn/huginn-single-process:v2026.12.26

# jemalloc: the same work in a third less memory than with the system's malloc.
USER root
RUN apt-get update && apt-get install -y --no-install-recommends libjemalloc2 && rm -rf /var/lib/apt/lists/*
USER 1001

# Upstream's start script copies .env.example into .env at every start, known invitation code
# and example addresses included. Keep only its harmless defaults; real variables win over them.
RUN grep -E '^[A-Z0-9_]+=' .env.example | \
      grep -vE '^(APP_SECRET_TOKEN|DOMAIN|PORT|DATABASE_|FORCE_SSL|INVITATION_CODE|SKIP_INVITATION_CODE|SMTP_|EMAIL_FROM_ADDRESS|TIMEZONE|ENABLE_INSECURE_AGENTS|AGENT_PROXY|USE_EVERNOTE_SANDBOX)' > .env && \
    test -s .env

# The image is set up for MySQL and carries the Postgres driver too, so for Postgres only the
# choice of gems is settled here, once, instead of at every start. Agent gems
# (https://github.com/huginn/huginn/wiki) are installed here when ADDITIONAL_GEMS is set; the
# image has no compiler, and many gems need one.
ARG ADDITIONAL_GEMS=
ENV DATABASE_ADAPTER=postgresql \
    ADDITIONAL_GEMS=$ADDITIONAL_GEMS
USER root
RUN if [ -n "$ADDITIONAL_GEMS" ]; then \
      apt-get update && \
      apt-get install -y --no-install-recommends build-essential zlib1g-dev libyaml-dev libssl-dev \
        libffi-dev libxml2-dev libxslt-dev libcurl4-openssl-dev libpq-dev && \
      rm -rf /var/lib/apt/lists/*; \
    fi
USER 1001
RUN export APP_SECRET_TOKEN=build && \
    bundle install && \
    bundle check && \
    bundle exec bootsnap precompile --gemfile app/ lib/ config/

COPY --chown=1001:0 railway/ /app/railway/
COPY --chown=1001:0 railway/initializer.rb /app/config/initializers/railway.rb
COPY --chown=1001:0 railway/railway.rake /app/lib/tasks/railway.rake
COPY --chown=1001:0 railway/huginn_worker.rb /app/lib/puma/plugin/huginn_worker.rb
RUN chmod 0755 railway/entrypoint.sh

# Settings that are the same for every deploy; the template's variables hold the rest.
#   MAX_FAILED_LOGIN_ATTEMPTS  railway/initializer.rb limits each address to 10 failed sign-ins;
#                              with upstream's 10 per account a stranger could lock out the owner
ENV RAILS_LOG_TO_STDOUT=true \
    RAILS_SERVE_STATIC_FILES=true \
    FORCE_SSL=true \
    MAX_FAILED_LOGIN_ATTEMPTS=100 \
    LD_PRELOAD=libjemalloc.so.2

CMD ["/app/railway/entrypoint.sh"]
