# Sends Ruby code to the legacy bridge running inside SketchUp 2014 to 2018
# (server.rb in this folder), and prints the result.
#
#   ruby tools/sketchup-bridge/legacy/client.rb "Sketchup.version"
#   ruby tools/sketchup-bridge/legacy/client.rb < script.rb
#   ruby tools/sketchup-bridge/legacy/client.rb --timeout 60 < script.rb
#
# Runs outside SketchUp, with any Ruby 2.7 or newer, and needs no gems.
#
# It is separate from ../client.rb for its time limit and its exit statuses.
# Code sent to an old SketchUp version to look into a crash may crash it, or
# never return, and the caller has to tell those apart:
#
#   0  the code returned
#   1  the code raised an error
#   2  no bridge is listening
#   3  the connection closed without a reply, so SketchUp most likely crashed
#   4  no reply within the time limit, so the code is still running, or never
#      returned

require 'json'
require 'socket'
require 'timeout'

module SketchUpBridge
  module Legacy

    HOST = '127.0.0.1'
    PORT = 7201 # Keep in sync with server.rb.

    # Seconds to wait for a reply, unless `--timeout` says otherwise.
    DEFAULT_TIMEOUT = 20

    class NotRunning < StandardError; end
    class NoReply < StandardError; end
    class ConnectionLost < StandardError; end

    # Returns the bridge's response: a Hash with "success", "output", and either
    # "result", or "error" and "backtrace".
    #
    # @param [String] code
    # @param [Numeric] timeout seconds to wait for the reply
    def self.evaluate(code, timeout = DEFAULT_TIMEOUT)
      socket = connect
      begin
        reply = Timeout.timeout(timeout) do
          socket.write(code.encode(Encoding::UTF_8))
          socket.close_write
          socket.read
        end
      rescue Timeout::Error
        raise NoReply, "No reply within #{format('%g', timeout)} seconds. The code is still running, or never returned."
      rescue SystemCallError => error
        raise ConnectionLost, "The connection was lost before a reply (#{error.class}). SketchUp most likely crashed."
      ensure
        socket.close
      end
      raise ConnectionLost, 'The connection closed without a reply. SketchUp most likely crashed.' if reply.to_s.empty?

      JSON.parse(reply.force_encoding(Encoding::UTF_8))
    end

    def self.connect
      TCPSocket.new(HOST, PORT)
    rescue Errno::ECONNREFUSED
      raise NotRunning, "The legacy SketchUp bridge is not running (nothing is listening on #{HOST}:#{PORT}). " \
                        'Start SketchUp 2014 to 2018 with: ruby tools/debug-sketchup.rb <version> --bridge'
    end

  end
end

if $PROGRAM_NAME == __FILE__
  timeout = SketchUpBridge::Legacy::DEFAULT_TIMEOUT
  if ARGV.first == '--timeout'
    timeout = Float(ARGV[1], exception: false)
    abort('Usage: client.rb [--timeout SECONDS] [CODE]   (the code is read from stdin when not given)') unless timeout
    ARGV.shift(2)
  end
  code = ARGV.empty? ? $stdin.read : ARGV.join(' ')

  begin
    response = SketchUpBridge::Legacy.evaluate(code, timeout)
  rescue SketchUpBridge::Legacy::NotRunning => error
    warn(error.message)
    exit(2)
  rescue SketchUpBridge::Legacy::ConnectionLost => error
    warn(error.message)
    exit(3)
  rescue SketchUpBridge::Legacy::NoReply => error
    warn(error.message)
    exit(4)
  end

  print(response['output'])
  puts(response['result']) if response['success']

  # The error goes to stderr, so that stdout holds only what the code printed
  # and returned.
  $stdout.flush
  unless response['success']
    warn(response['error'])
    response['backtrace'].each { |line| warn("  #{line}") }
    exit(1)
  end
end
