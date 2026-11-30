# The bridge for SketchUp 2014 to 2018, whose Ruby is too old to parse
# ../server.rb. It runs Ruby code sent over TCP inside SketchUp, and has none of
# what ../server.rb adds to that: the frame in the viewport, the check on which
# model is active, and the test runner. It is for looking into how an old
# SketchUp version behaves, such as a crash that only happens there. See the
# "Legacy bridge" section of ../README.md.
#
# Started by `ruby tools/debug-sketchup.rb <version> --bridge`, which passes this
# file to SketchUp with the `-RubyStartup` switch.
#
# Protocol: connect to 127.0.0.1:7201, send the code, then half-close the
# connection. The server replies with a single JSON object and closes it.
#
# This file has to parse and run with Ruby 2.0, which is what SketchUp 2014
# has. That rules out what ../server.rb uses from later versions, such as `&.`,
# `<<~`, `String#match?`, `String#scrub`, and `exception: false` on the
# non-blocking socket calls.

require 'json'
require 'socket'
require 'stringio'
require 'tmpdir'

module SketchUpBridge
  module Legacy

    # Not the port of ../server.rb, so that both bridges can run at the same
    # time, each in its own SketchUp version. Keep in sync with client.rb, and
    # with the message in ../../debug-sketchup.rb.
    PORT = 7201

    # Every request is written to this file before it runs, and code sent
    # through the bridge can add lines with `log`. A crash takes the Ruby
    # Console with it, and the file then shows how far the code got.
    LOG_PATH = File.join(Dir.tmpdir, 'sketchup-bridge-legacy.log')

    # Seconds between two checks for new connections and incoming data.
    POLL_INTERVAL = 0.05

    # Seconds after which a connection that hasn't finished sending is dropped.
    # Without a limit, a client that never half-closes would be held open
    # forever.
    REQUEST_TIMEOUT = 30

    # Longest result or output returned, in characters.
    MAX_TEXT_LENGTH = 50_000

    # Browsers can send requests to localhost too. Refusing anything that looks
    # like HTTP means a web page can't use the bridge to run code in SketchUp.
    HTTP_REQUEST = %r{\A[A-Z]+ \S+ HTTP/\d}

    # What a non-blocking socket call raises when it would have to wait.
    NOT_READY = [IO::WaitReadable, Errno::EWOULDBLOCK, Errno::EAGAIN, Errno::EINTR].freeze

    Request = Struct.new(:socket, :buffer, :started)

    def self.start
      return if @server

      # Before anything else, so that a log file that can't be written stops the
      # bridge from starting, instead of leaving it running without a log.
      log("Starting in SketchUp #{Sketchup.version}, Ruby #{RUBY_VERSION}.")
      @server = TCPServer.new('127.0.0.1', PORT)
      @requests = []
      @busy = false
      UI.start_timer(POLL_INTERVAL, true) { poll }
      puts "SketchUp legacy bridge: listening on 127.0.0.1:#{PORT}, logging to #{LOG_PATH}"
    rescue SystemCallError => error
      puts "SketchUp legacy bridge: could not start: #{error.message}"
    end

    # Adds a line to the log file. Call it from code sent through the bridge, on
    # both sides of a call that may crash SketchUp or never return.
    #
    # The file is opened and closed for every line, so that the line is on disk
    # when SketchUp crashes right after.
    #
    # @param [String] message
    def self.log(message)
      File.open(LOG_PATH, 'a') { |file| file.puts("#{Time.now.strftime('%Y-%m-%d %H:%M:%S')} #{message}") }
    end

    # Everything happens on the main thread, from a timer, and never blocks, for
    # the reasons given in ../server.rb.
    def self.poll
      # A timer keeps firing while code it runs shows a modal dialog, such as
      # UI.messagebox. Don't start on another request in the middle of one.
      #
      # When SketchUp abandons the Ruby call that a request's code is in, the
      # `ensure` below never runs. The flag then stays set, and the bridge
      # answers nothing more until SketchUp is restarted.
      return if @busy

      begin
        @busy = true
        accept_connections
        @requests.reject! { |request| service(request) }
      rescue StandardError => error
        puts "SketchUp legacy bridge: #{error.class}: #{error.message}"
      ensure
        @busy = false
      end
    end

    def self.accept_connections
      loop { @requests << Request.new(@server.accept_nonblock, String.new, Time.now) }
    rescue *NOT_READY
      nil
    end

    # Reads whatever has arrived, and responds once the client has finished
    # sending. Returns true when the request is done with.
    def self.service(request)
      loop { request.buffer << request.socket.read_nonblock(65_536) }
    rescue *NOT_READY
      return false if Time.now - request.started < REQUEST_TIMEOUT

      close(request.socket)
      true
    rescue EOFError
      respond(request.socket, request.buffer)
      true
    rescue SystemCallError, IOError
      close(request.socket)
      true
    end

    def self.respond(socket, code)
      response = evaluate(code.force_encoding(Encoding::UTF_8))
      socket.write(JSON.generate(response))
    rescue SystemCallError, IOError => error
      log("Could not reply: #{error.class}: #{error.message}")
    ensure
      close(socket)
    end

    # Before Ruby 2.3, closing a socket that is already closed raises an error.
    def self.close(socket)
      socket.close
    rescue IOError
      nil
    end

    def self.evaluate(code)
      return failure('The request is not valid UTF-8.') unless code.valid_encoding?
      return failure('HTTP requests are not accepted.') if code =~ HTTP_REQUEST

      log("Running:\n#{code}")
      response = capture(code)
      log(response[:success] ? 'Returned.' : "Raised #{response[:error]}")
      response
    end

    def self.capture(code)
      output = StringIO.new
      stdout = $stdout
      stderr = $stderr
      $stdout = output
      $stderr = output
      begin
        # Top level, like the Ruby Console, so local variables persist from one
        # request to the next.
        value = TOPLEVEL_BINDING.eval(code, '(bridge)', 1)
        { success: true, result: text(value.inspect), output: text(output.string) }
      rescue Exception => error # rubocop:disable Lint/RescueException
        # Exception rather than StandardError, so that a syntax error or `exit`
        # is reported back too. SketchUp traps `exit` itself, but not `exit!`,
        # which closes SketchUp without a reply.
        failure("#{error.class}: #{error.message}", backtrace(error), output.string)
      ensure
        $stdout = stdout
        $stderr = stderr
      end
    end

    def self.failure(message, backtrace = [], output = '')
      { success: false, error: text(message), backtrace: backtrace, output: text(output) }
    end

    # The frames from the evaluated code, without the bridge's own below them.
    def self.backtrace(error)
      lines = error.backtrace || []
      lines.take_while { |line| !line.start_with?(__FILE__) }.first(20).map { |line| text(line) }
    end

    # JSON needs valid UTF-8, and a huge result helps nobody. Ruby 2.0 has no
    # `String#scrub` to replace invalid bytes with. Converting to UTF-16 and
    # back replaces them, which converting UTF-8 to UTF-8 doesn't do.
    def self.text(string)
      string = string.to_s.encode(Encoding::UTF_16, invalid: :replace, undef: :replace).encode(Encoding::UTF_8)
      return string if string.length <= MAX_TEXT_LENGTH

      "#{string[0, MAX_TEXT_LENGTH]}\n... (#{string.length - MAX_TEXT_LENGTH} more characters)"
    end

  end
end

SketchUpBridge::Legacy.start
