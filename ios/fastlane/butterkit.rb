# Talks to ButterKit's MCP bridge: newline-delimited JSON-RPC over stdio.
#
# The bridge launches the ButterKit app on its first tool call if the app is
# not running, and a launched app takes keyboard focus. So `start` refuses to
# spawn the bridge unless ButterKit is already running.

require "json"
require "open3"
require "timeout"

class ButterKit
  BRIDGE = "/Applications/ButterKit.app/Contents/MacOS/butterkit-mcp".freeze
  PROTOCOL_VERSION = "2025-06-18".freeze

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
    bridge = new
    begin
      yield bridge
    ensure
      bridge.close
    end
  end

  def initialize
    @stdin, @stdout, @stderr, @wait = Open3.popen3(BRIDGE)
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

  def close
    @stdin.close unless @stdin.closed?
    Timeout.timeout(5) { @wait.value }
  rescue Timeout::Error
    Process.kill("TERM", @wait.pid)
  rescue Errno::ESRCH, IOError
    nil
  end

  private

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
      raise Error, "ButterKit's bridge closed the connection: #{@stderr.read_nonblock(4096, exception: false)}" if line.nil?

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
