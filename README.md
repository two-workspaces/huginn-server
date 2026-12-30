# Deploy and Host Huginn on Railway

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/huginn-server?referralCode=sLjDXb&utm_medium=integration&utm_source=button&utm_campaign=huginn-server)

[Huginn](https://github.com/huginn/huginn) is a system for building agents that do small online jobs for you: watch a page or feed, wait for a webhook, filter and reshape what arrives, and pass it on to another service. It is an open-source, self-hosted alternative to IFTTT and Zapier. This template runs the official Huginn v2026.12.26 image with its own Postgres, starts the background worker that agents need to run on schedule, creates your administrator account, and closes sign-up to strangers.

## About Hosting Huginn

**Sign in.** Wait for the first deploy, open the Huginn service's domain and sign in with `SEED_USERNAME` (`admin`) and the generated `SEED_PASSWORD` from the service's **Variables** tab. Change the password in Huginn under **Account**. If you forget it, set a new `SEED_PASSWORD` in Railway: the administrator gets it at the next start.

**Your first agents.** Huginn creates a small example scenario (a weather digest and an XKCD watcher). The weather agent needs a free API key and does nothing without one. Delete the examples whenever you like. **New Agent** explains every type next to its form, and **Dry Run** tries an agent without saving anything.

**Webhooks.** A Webhook Agent's page shows its address, `https://your-domain/users/1/web_requests/…/your-secret`. Anyone who knows the address can send to it, so use a long secret.

**Other users.** Someone can sign up only with your `INVITATION_CODE`. Each user sees only their own agents, events and credentials. Set `SKIP_INVITATION_CODE=true` to let anyone sign up; that lets strangers run agents on your bill.

**Email.** Email Agents need an SMTP server: set `SMTP_SERVER`, `SMTP_PORT`, `SMTP_USER_NAME`, `SMTP_PASSWORD` and `EMAIL_FROM_ADDRESS`, and `SMTP_SSL=true` with `SMTP_ENABLE_STARTTLS_AUTO=false` for port 465. Railway opens outbound SMTP on the Pro plan and above only. Without it, an Email Agent says so in its log. On any plan, a Post Agent can call your mail provider's HTTP API instead, and the Slack, Telegram and Pushover agents work as usual.

### Upgrading from v2026.11.30

Back up Postgres first: the update removes links between agents of different users and can't be undone by going back. Three things behave differently afterwards:

- A webhook that arrives while its agent is still busy gets a 503 answer, so let the sender retry.
- Webhook events no longer contain the `Authorization`, `Cookie` and `Referer` headers. If other people could create Webhook Agents on your site, change `APP_SECRET_TOKEN`, which signs everyone out.
- A CSV Agent with no `use_fields` writes one column for every key in the batch. Set `use_fields` if something downstream expects fixed columns.

## Common Use Cases

- Get told when a page, price or feed changes
- Collect several sources into one daily digest
- Receive a webhook, reshape it, and post it to Slack, Telegram or your own API
- Let an LLM agent summarize or sort what other agents find

## Dependencies for Huginn Hosting

- Postgres (included, private)

### Deployment Dependencies

- [Huginn on GitHub](https://github.com/huginn/huginn)
- [Huginn wiki: creating agents, examples, OAuth](https://github.com/huginn/huginn/wiki)
- [Template source on GitHub](https://github.com/two-workspaces/huginn-server)

### Implementation Details

- **Two services.** Huginn and Postgres. Upstream's image starts only the web app, and then no agent runs by itself. Here the same container also runs the scheduler and job worker, and starts it again if it ever stops.
- **Your data:** agents, events, credentials and users are all in Postgres on its volume. Redeploys and upgrades keep them. Credentials are stored there as plain text, which is how Huginn works.
- **Keep events for a while, not forever.** New agents keep their events forever unless you choose otherwise, so a busy agent fills the database. Pick a limit under **Keep events** in the agent's form.
- **Private addresses are off limits.** Agents' web requests go through Smokescreen, the proxy that comes with Huginn, so an agent can't reach your other Railway services, the container itself or cloud metadata. To let agents reach one of your own services, add `ALLOWED_PRIVATE_HOSTS=name.railway.internal` (several with commas). FTP, IMAP, MQTT and Jabber agents connect directly and aren't covered, so give the invitation code only to people you trust.
- **Shell Command and Local File agents stay off** in this template, whatever `ENABLE_INSECURE_AGENTS` says.
- **Sign-in limit:** ten failed attempts from one address block it for up to 15 minutes.
- **A clear page instead of a crash loop:** if a variable is malformed, Postgres can't be reached or the service has too little memory, the domain shows a page that says what to fix.
- **Custom domain:** add it to the Huginn service and set `DOMAIN` to your host name, without `https://`.
- **OAuth services** (GitHub, Google, Dropbox and others): add the key and secret variables named in Huginn's [.env.example](https://github.com/huginn/huginn/blob/master/.env.example).
- **Memory:** with a few agents, the Huginn service uses about 0.25 GB in a 0.5 GB container and about 0.35–0.45 GB without a limit; Postgres uses less than 0.1 GB. Below 900 MB Huginn runs one web process instead of two, so a slow page makes the others wait.
- **Huge pages:** an agent that parses a page of 10 MB or more can need several hundred MB for a moment. If the container is nearly full, the template stops the background worker and starts it again, so the site stays up; the agent's log then says it ran out of memory. Give the service 1 GB or more for such agents.
- **Upgrades:** the template pins a Huginn release. New releases are tested and pushed to the template's repository, and Railway offers them to your deploys as an update; migrations run on the next boot.

## Why Deploy Huginn on Railway?

Railway is a singular platform to deploy your infrastructure stack. Railway will host your infrastructure so you don't have to deal with configuration, while allowing you to vertically and horizontally scale it.

By deploying Huginn on Railway, you are one step closer to supporting a complete full-stack application with minimal burden. Host your servers, databases, AI agents, and more on Railway.

---

This is an independent community template, not affiliated with or endorsed by the Huginn project. Huginn and its icon are MIT licensed, Copyright (c) 2013 Andrew Cantino; the template's own files are MIT too.
