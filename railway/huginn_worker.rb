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
      status = wait_for(@pid)
      @pid = nil
      break if @stopping
      next if @recycled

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
  # It finishes the job it is on first; the schedule goes on where it was.
  def wait_for(pid)
    @recycled = false
    max = ENV["DELAYED_JOB_MAX_MEMORY"].to_i
    (1..).each do |second|
      _, status = Process.wait2(pid, Process::WNOHANG)
      return status if status

      sleep 1
      next if max.zero? || @recycled || @stopping || second % 30 != 0

      # Pss: what it shares with Puma counts for half
      used = File.read("/proc/#{pid}/smaps_rollup")[/^Pss:\s+(\d+)/, 1].to_i / 1024 rescue 0
      next unless used > max

      puts "railway: the background worker uses #{used} MB (over #{max}); replacing it"
      @recycled = true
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
    load Rails.root.join("bin/threaded.rb").to_s
    exit!(0)
  rescue Exception => e # rubocop:disable Lint/RescueException
    warn "railway: background worker: #{e.class}: #{e.message}", *e.backtrace.first(8)
    exit!(1)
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
