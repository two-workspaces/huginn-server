# frozen_string_literal: true

require "puma/plugin"

# Runs Huginn's bin/threaded.rb (the scheduler and the job worker, without which no agent runs on
# its own) as a child of Puma, and starts it again within seconds if it ever ends.
Puma::Plugin.create do
  def start(launcher)
    @launcher = launcher
    launcher.events.after_booted { in_thread { supervise } unless @supervising }
    launcher.events.after_stopped { stop_worker }
    launcher.events.before_restart { stop_worker }
  end

  private

  def in_thread(&block)
    @supervising = true
    Thread.new(&block).tap { |t| t.name = "huginn-worker-supervisor" }
  end

  def supervise
    Process.warmup # fewer pages to copy after the fork
    until @stopping
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      @pid = fork { run_worker }
      puts "railway: background worker started (pid #{@pid})"
      File.write("/tmp/huginn-worker.pid", @pid.to_s) rescue nil # for memory-guard.sh
      status = wait_for(@pid)
      File.delete("/tmp/huginn-worker.pid") rescue nil
      @pid = nil
      @killed = status.termsig == 9
      break if @stopping
      next if @recycled && !@killed

      ran = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      wait = ran < 60 ? 15 : 2
      reason = status.signaled? ? "signal #{status.termsig}" : "code #{status.exitstatus}"
      puts "railway: the background worker ended (#{reason}); starting it again in #{wait} seconds"
      sleep wait
    end
  rescue Errno::ECHILD
    retry unless @stopping
  end

  # Like Huginn's own job master, replace a worker that has grown past DELAYED_JOB_MAX_MEMORY (MB).
  # It finishes the job it is on first (a job may take two minutes); the schedule goes on where it was.
  def wait_for(pid)
    @recycled = nil
    max = ENV["DELAYED_JOB_MAX_MEMORY"].to_i
    (1..).each do |second|
      _, status = Process.wait2(pid, Process::WNOHANG)
      return status if status

      sleep 1
      Process.kill("KILL", pid) if @recycled && second == @recycled + 150
      next if max.zero? || @recycled || @stopping || second % 10 != 0

      # Pss: what it shares with Puma counts for half
      used = File.read("/proc/#{pid}/smaps_rollup")[/^Pss:\s+(\d+)/, 1].to_i / 1024 rescue 0
      next unless used > max

      puts "railway: the background worker uses #{used} MB (over #{max}); replacing it"
      @recycled = second
      Process.kill("TERM", pid)
    end
  end

  def run_worker
    %w[INT TERM QUIT USR1 USR2 HUP CHLD TTIN TTOU].each { |s| trap(s, "DEFAULT") rescue nil }
    $0 = "huginn background worker"
    # Out of memory: let the kernel take this process, which comes back, rather than Puma.
    File.write("/proc/self/oom_score_adj", "500") rescue nil
    @launcher.binder.ios.each { |io| io.close rescue nil }
    parent = Process.ppid
    Thread.new { sleep 2 while Process.ppid == parent; exit!(1) }
    ActiveRecord::Base.establish_connection
    give_up_lost_jobs if @killed
    load Rails.root.join("bin/threaded.rb").to_s
    exit!(0)
  rescue Exception => e # rubocop:disable Lint/RescueException
    warn "railway: background worker: #{e.class}: #{e.message}", *e.backtrace.first(8)
    exit!(1)
  end

  # The worker was killed (out of memory, as a rule) in the middle of these jobs. Without this the
  # same job would come first again and again, and no other agent would get its turn. A scheduled
  # check is dropped, as the next one is on its way; anything else is tried again later, 5 times.
  def give_up_lost_jobs
    Delayed::Job.where.not(locked_at: nil).where(failed_at: nil).find_each do |job|
      data = job.payload_object.job_data rescue {}
      message = "The background worker was killed while it ran this job, probably because the service ran out of memory."
      puts "railway: lost job #{job.id} (#{data["job_class"]} #{Array(data["arguments"]).first}): #{message}"
      job.attempts += 1
      job.last_error = message
      job.locked_at = job.locked_by = nil
      if data["job_class"] == "AgentCheckJob" || job.attempts >= Delayed::Worker.max_attempts
        job.failed_at = Time.current
        job.uniqueness_key = nil # or the agent's next check would count as a duplicate
      else
        job.run_at = job.reschedule_at
      end
      job.save!
      Agent.find_by(id: Array(data["arguments"]).first)&.error("#{message} Give it more memory, or make this agent fetch less.")
    end
  rescue StandardError => e
    warn "railway: lost jobs: #{e.class}: #{e.message}"
  end

  # A job that is still running gets 15 seconds; one cut off is picked up again after the restart.
  def stop_worker
    @stopping = true
    pid = @pid or return
    Process.kill("TERM", pid)
    150.times do
      return if @pid.nil?

      sleep 0.1
    end
    Process.kill("KILL", pid)
  rescue Errno::ESRCH
    nil
  end
end
