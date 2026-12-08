/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import IntegrationShared
import NIO
import NIOHTTP1

// Tiny HTTP server used by Scripts/run-integration-tests.sh, so the demo app's
// requests have predictable responses without depending on the public
// internet:
//
// - GET /health returns 200.
// - GET /status/<code> returns <code>.
// - GET /redirect/<n> redirects n times, then returns 200.
// - GET /delay/<ms> returns 200 after <ms> milliseconds.
// - GET /hn/v0/... serves HackerNewsFixtures in the shape of the Hacker News API,
//   and GET /article/<id> a page for each story.
//
// With --request-log <path>, every request is appended to <path> as one JSON
// line with its method, target (path and query) and traceparent header, so the assertions can
// check what reached the server. The runner moves the file after each launch.
//
// Telemetry itself goes to the OpenTelemetry Collector, not here.

var port = 4319
var requestLogPath: String?
var iterator = CommandLine.arguments.dropFirst().makeIterator()
while let argument = iterator.next() {
  switch (argument, iterator.next()) {
  case let ("--port", value?) where Int(value) != nil:
    port = Int(value)!
  case let ("--request-log", value?):
    requestLogPath = value
  default:
    FileHandle.standardError.write(Data("usage: IntegrationStatusServer [--port <port>] [--request-log <path>]\n".utf8))
    exit(2)
  }
}
let requestLog = requestLogPath

struct Response {
  var status: HTTPResponseStatus
  var body: Data
  var headers: [(String, String)] = [("Content-Type", "application/json")]
  var delay: TimeAmount = .zero
}

func response(method: HTTPMethod, path: String, host: String) -> Response {
  let notFound = Response(status: .notFound, body: Data("not found\n".utf8))
  guard method == .GET else { return notFound }
  if path == "/health" {
    return Response(status: .ok, body: Data("ok\n".utf8))
  }
  if let code = integer(after: "/status/", in: path), (100 ... 599).contains(code) {
    return Response(status: HTTPResponseStatus(statusCode: code), body: Data("{\"status\":\(code)}\n".utf8))
  }
  if let remaining = integer(after: "/redirect/", in: path), remaining >= 0 {
    guard remaining > 0 else { return Response(status: .ok, body: Data("{\"redirected\":true}\n".utf8)) }
    return Response(status: .found, body: Data(), headers: [("Location", "/redirect/\(remaining - 1)")])
  }
  if let milliseconds = integer(after: "/delay/", in: path), milliseconds >= 0 {
    return Response(status: .ok, body: Data("{\"delay\":\(milliseconds)}\n".utf8), delay: .milliseconds(Int64(milliseconds)))
  }
  if let body = HackerNewsFixtures.body(for: path, origin: "http://\(host)") {
    return Response(status: .ok, body: body)
  }
  if let page = HackerNewsFixtures.article(for: path) {
    return Response(status: .ok, body: page, headers: [("Content-Type", "text/html; charset=utf-8")])
  }
  return notFound
}

func integer(after prefix: String, in path: String) -> Int? {
  guard path.hasPrefix(prefix) else { return nil }
  return Int(path.dropFirst(prefix.count))
}

func logRequest(_ head: HTTPRequestHead) {
  guard let requestLog else { return }
  var entry = ["method": head.method.rawValue, "target": head.uri]
  entry["traceparent"] = head.headers.first(name: "traceparent")
  guard var line = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return }
  line.append(0x0A)
  if !FileManager.default.fileExists(atPath: requestLog) {
    FileManager.default.createFile(atPath: requestLog, contents: nil)
  }
  guard let handle = FileHandle(forWritingAtPath: requestLog) else { return }
  defer { try? handle.close() }
  _ = try? handle.seekToEnd()
  try? handle.write(contentsOf: line)
}

final class StatusHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = HTTPServerRequestPart
  typealias OutboundOut = HTTPServerResponsePart

  private var head: HTTPRequestHead?

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    switch unwrapInboundIn(data) {
    case let .head(head):
      self.head = head
    case .body:
      break
    case .end:
      guard let head else { return }
      self.head = nil
      let path = head.uri.split(separator: "?", maxSplits: 1).first.map(String.init) ?? head.uri
      logRequest(head)
      let host = head.headers.first(name: "Host") ?? "localhost"
      let response = response(method: head.method, path: path, host: host)
      context.eventLoop.scheduleTask(in: response.delay) { [self] in
        write(response, version: head.version, context: context)
      }
    }
  }

  private func write(_ response: Response, version: HTTPVersion, context: ChannelHandlerContext) {
    var headers = HTTPHeaders(response.headers)
    headers.add(name: "Content-Length", value: String(response.body.count))
    context.write(wrapOutboundOut(.head(HTTPResponseHead(version: version, status: response.status, headers: headers))), promise: nil)
    var buffer = context.channel.allocator.buffer(capacity: response.body.count)
    buffer.writeBytes(response.body)
    context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
    context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
  }

  func errorCaught(context: ChannelHandlerContext, error: Error) {
    context.close(promise: nil)
  }
}

let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
let channel = try ServerBootstrap(group: group)
  .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
  .childChannelInitializer { channel in
    channel.pipeline.configureHTTPServerPipeline(withErrorHandling: true).flatMap {
      channel.pipeline.addHandler(StatusHandler())
    }
  }
  .bind(host: "127.0.0.1", port: port)
  .wait()

print("IntegrationStatusServer listening on \(channel.localAddress!)")
fflush(stdout)
signal(SIGTERM) { _ in exit(0) }
signal(SIGINT) { _ in exit(0) }
try channel.closeFuture.wait()
