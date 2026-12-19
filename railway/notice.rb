# frozen_string_literal: true

# Answers every request with HTTP 200 and a page saying why Huginn isn't running. Railway's
# healthcheck passes, so the deploy stays up and shows the page instead of restarting in a
# loop. Usage: notice.rb PORT TITLE BODY (plain Ruby, no gems)
require "cgi/escape"
require "socket"

port, title, body = Integer(ARGV[0]), ARGV[1].to_s, ARGV[2].to_s
page = <<~HTML
  <!doctype html><html lang="en"><head><meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta http-equiv="refresh" content="30">
  <title>Huginn is not running</title>
  <style>body{font:16px/1.5 system-ui,sans-serif;max-width:42rem;margin:4rem auto;padding:0 1rem;color:#222}
  h1{font-size:1.4rem}p{white-space:pre-line}</style></head>
  <body><h1>Huginn is not running: #{CGI.escapeHTML(title)}</h1><p>#{CGI.escapeHTML(body)}</p>
  <p>Fix it in the service's Variables tab on Railway; changing a variable redeploys the service.
  The deploy logs have the details. This page reloads every 30 seconds.</p>
  </body></html>
HTML
head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: #{page.bytesize}\r\n" \
       "Cache-Control: no-store\r\nConnection: close\r\n\r\n"

# As the container's PID 1 (the entrypoint execs it), SIGTERM would be ignored without a handler.
trap("TERM") { exit!(0) }
trap("INT") { exit!(0) }

server = begin
  TCPServer.new("::", port)
rescue SystemCallError
  TCPServer.new("0.0.0.0", port)
end
$stdout.puts "railway: serving the notice page on port #{port}"
$stdout.flush
loop do
  client = server.accept
  Thread.new(client) do |io|
    io.timeout = 10
    request = io.gets("\n", 8192).to_s
    while (line = io.gets("\n", 8192)) && line.strip != ""; end
    io.write(head)
    io.write(page) unless request.start_with?("HEAD ")
    io.close_write
    io.read(65_536) # let a request body drain, so the answer isn't lost to a reset
  rescue SystemCallError, IOError
    nil
  ensure
    io.close unless io.closed?
  end
end
