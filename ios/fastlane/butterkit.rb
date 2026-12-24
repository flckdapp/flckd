# Talks to ButterKit's MCP bridge: newline-delimited JSON-RPC over stdio.
#
# The bridge launches the ButterKit app on its first tool call if the app is
# not running, and a launched app takes keyboard focus. So `start` refuses to
# spawn the bridge unless ButterKit is already running.

require "fileutils"
require "json"
require "timeout"

class ButterKit
  BRIDGE = "/Applications/ButterKit.app/Contents/MacOS/butterkit-mcp".freeze
  PROTOCOL_VERSION = "2025-06-18".freeze
  # The bridge's stderr goes to a file, so a chatty bridge can't fill a pipe
  # nobody reads and stall.
  LOG_DIR = File.expand_path("../_release/logs", __dir__)
  CLOSE_GRACE_SECONDS = 5

  class Error < StandardError; end

  def self.running?
    system("pgrep", "-x", "ButterKit", out: File::NULL, err: File::NULL)
  end

  def self.open
    raise Error, "ButterKit's MCP bridge is missing at #{BRIDGE}. Install ButterKit." unless File.executable?(BRIDGE)
    unless running?
      raise Error, "ButterKit is not running. Open it yourself first; the lane won't launch it, " \
                   "because a launched app takes keyboard focus."
    end
    bridge = nil
    begin
      bridge = new
      yield bridge
    ensure
      bridge&.close
    end
  end

  def initialize
    FileUtils.mkdir_p(LOG_DIR)
    @log_path = File.join(LOG_DIR, "butterkit-bridge.log")
    child_in, @stdin = IO.pipe
    @stdout, child_out = IO.pipe
    @pid = Process.spawn(BRIDGE, in: child_in, out: child_out, err: [@log_path, "a"])
    child_in.close
    child_out.close
    @next_id = 0
    request("initialize", {
      protocolVersion: PROTOCOL_VERSION,
      capabilities: {},
      clientInfo: { name: "flckd-fastlane", version: "1.0" }
    })
    notify("notifications/initialized")
  end

  # Calls a tool and returns [parsed, raw]. `parsed` is structuredContent when
  # the tool sends it, else the text content parsed as JSON when it is JSON,
  # else the text. `raw` is the full MCP result, which carries images.
  def call(tool, arguments = {}, timeout: 300)
    result = request("tools/call", { name: tool, arguments: arguments }, timeout: timeout)
    text = Array(result["content"]).select { |c| c["type"] == "text" }.map { |c| c["text"] }.join("\n")
    raise Error, "ButterKit #{tool} failed: #{text}" if result["isError"]

    parsed = result["structuredContent"]
    if parsed.nil?
      parsed = begin
        JSON.parse(text)
      rescue JSON::ParserError
        text
      end
    end
    [parsed, result]
  end

  # PNG bytes of the first image in a tool result, or nil.
  def self.image_bytes(raw)
    image = Array(raw["content"]).find { |c| c["type"] == "image" }
    image && image["data"].unpack1("m")
  end

  # Closing stdin asks the bridge to exit. If it hasn't within the grace
  # period it gets TERM, then KILL, and is always reaped.
  def close
    return if @pid.nil?

    @stdin.close unless @stdin.closed?
    @stdout.close unless @stdout.closed?
    return @pid = nil if wait_for_exit(CLOSE_GRACE_SECONDS)

    signal("TERM")
    return @pid = nil if wait_for_exit(CLOSE_GRACE_SECONDS)

    signal("KILL")
    Process.wait(@pid)
    @pid = nil
  rescue Errno::ECHILD
    @pid = nil
  end

  private

  def wait_for_exit(seconds)
    deadline = Time.now + seconds
    loop do
      return true if Process.wait(@pid, Process::WNOHANG)
      return false if Time.now >= deadline

      sleep(0.1)
    end
  rescue Errno::ECHILD
    true
  end

  def signal(name)
    Process.kill(name, @pid)
  rescue Errno::ESRCH
    nil
  end

  def notify(method, params = nil)
    message = { jsonrpc: "2.0", method: method }
    message[:params] = params if params
    @stdin.puts(JSON.generate(message))
    @stdin.flush
  end

  def request(method, params, timeout: 60)
    id = (@next_id += 1)
    @stdin.puts(JSON.generate({ jsonrpc: "2.0", id: id, method: method, params: params }))
    @stdin.flush
    deadline = Time.now + timeout
    loop do
      remaining = deadline - Time.now
      raise Error, "ButterKit did not answer #{method} within #{timeout} s" if remaining <= 0
      ready = IO.select([@stdout], nil, nil, remaining)
      next unless ready

      line = @stdout.gets
      raise Error, "ButterKit's bridge closed the connection. Its log: #{@log_path}" if line.nil?

      message = begin
        JSON.parse(line)
      rescue JSON::ParserError
        next # log noise on stdout
      end
      next unless message["id"] == id

      raise Error, "ButterKit #{method}: #{message['error']['message']}" if message["error"]

      return message["result"]
    end
  end
end
