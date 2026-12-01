# Sends Ruby code to the bridge running inside SketchUp (server.rb).
#
# From a terminal:
#
#   ruby tools/sketchup-bridge/client.rb "Sketchup.active_model.title"
#   ruby tools/sketchup-bridge/client.rb < script.rb
#   ruby tools/sketchup-bridge/client.rb --description "Counting entities" "..."
#   ruby tools/sketchup-bridge/client.rb --port 7203 "..."
#
# The port is that of the bridge to talk to, when it wasn't started on the
# default one. The environment variable SKETCHUP_BRIDGE_PORT sets it too, which
# is how mcp_server.rb is pointed at another bridge, and how the launcher tells
# the bridge which port to listen on.
#
# Also required by mcp_server.rb. Runs outside SketchUp, with any Ruby 2.7 or
# newer, and needs no gems.

require 'json'
require 'socket'

module SketchUpBridge

  HOST = '127.0.0.1'
  DEFAULT_PORT = 7200 # Keep in sync with server.rb.
  # Keep in sync with server.rb and ../debug-sketchup.rb.
  PORT_VARIABLE = 'SKETCHUP_BRIDGE_PORT'.freeze
  PORTS = (1..65_535).freeze

  # Starts the line that can precede the code, to say what the code is for.
  # Keep in sync with server.rb.
  DESCRIPTION = '# bridge-description:'.freeze

  class NotRunning < StandardError; end
  class InvalidPort < StandardError; end

  # Returns the bridge's response: a Hash with "success", "output", and either
  # "result", or "error" and "backtrace". Also "model", which `model_status`
  # turns into text, and "model_changed", which is true when the bridge
  # refused to run the code because the active model was switched.
  #
  # @param [String] code
  # @param [String, nil] description a few words on what the code is for,
  #   which SketchUp shows the user while it runs
  def self.evaluate(code, description = nil)
    code = "#{DESCRIPTION} #{description.to_s.gsub(/\s+/, ' ').strip}\n#{code}" if description
    socket = connect
    begin
      socket.write(code.encode(Encoding::UTF_8))
      socket.close_write
      JSON.parse(socket.read.force_encoding(Encoding::UTF_8))
    ensure
      socket.close
    end
  end

  class << self

    # The port of the bridge to talk to. It is the one in the environment
    # variable SKETCHUP_BRIDGE_PORT, or else the default port, until it is set.
    # An empty variable counts as one that is not set.
    #
    # @return [Integer]
    # @raise [InvalidPort]
    def port
      @port ||= begin
        value = ENV[PORT_VARIABLE].to_s
        value.empty? ? DEFAULT_PORT : parse_port(value, "The environment variable #{PORT_VARIABLE}")
      end
    end

    # @param [Integer, String] value
    # @raise [InvalidPort]
    def port=(value)
      @port = parse_port(value, 'The port')
    end

    private

    # @param [Integer, String] value
    # @param [String] source What the value is, to start the error message with.
    # @return [Integer]
    # @raise [InvalidPort]
    def parse_port(value, source)
      port = Integer(value.to_s, 10, exception: false)
      return port if port && PORTS.cover?(port)

      raise InvalidPort, "#{source} must be a port number from #{PORTS.min} to #{PORTS.max}, " \
                         "and is #{value.inspect}."
    end

  end

  def self.connect
    TCPSocket.new(HOST, port)
  rescue Errno::ECONNREFUSED
    start = 'ruby tools/debug-sketchup.rb <version> --bridge'
    start += " --bridge-port #{port}" unless port == DEFAULT_PORT
    raise NotRunning, "The SketchUp bridge is not running (nothing is listening on #{HOST}:#{port}). " \
                      "Start SketchUp with: #{start}"
  end

  # One line saying which model the code ran in. Nil when the response doesn't
  # say, which is when the request was refused.
  def self.model_status(response)
    return nil unless response.key?('model')

    model = response['model']
    return '[Active model: none]' unless model

    name = model['path'].empty? ? 'untitled, not saved to a file' : model['path']
    "[Active model: #{name}, #{model['modified'] ? 'with' : 'without'} unsaved changes]"
  end

end

if $PROGRAM_NAME == __FILE__
  usage = 'Usage: client.rb [--port PORT] [--description TEXT] [CODE]   ' \
          '(the code is read from stdin when not given)'
  description = nil
  while ['--port', '--description'].include?(ARGV.first)
    abort(usage) if ARGV.size < 2
    option, value = ARGV.shift(2)
    if option == '--description'
      description = value
    else
      begin
        SketchUpBridge.port = value
      rescue SketchUpBridge::InvalidPort => error
        abort(error.message)
      end
    end
  end
  code = ARGV.empty? ? $stdin.read : ARGV.join(' ')

  begin
    response = SketchUpBridge.evaluate(code, description)
  rescue SketchUpBridge::NotRunning, SketchUpBridge::InvalidPort => error
    abort(error.message)
  end

  print(response['output'])
  puts(response['result']) if response['success']

  # On stderr, so that stdout holds only what the code printed and returned.
  $stdout.flush
  unless response['success']
    warn(response['error'])
    response['backtrace'].each { |line| warn("  #{line}") }
  end
  status = SketchUpBridge.model_status(response)
  warn(status) if status
  exit(1) unless response['success']
end
