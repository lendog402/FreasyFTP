import Foundation
import Darwin

// MARK: - Configuration

private let ioQueue = DispatchQueue(label: "com.freasyftp.ftp.io", qos: .userInitiated)
private let chunkSize = 32 * 1024
private let socketTimeoutSeconds = 60

// MARK: - FTP Client
//
// A native, dependency-free FTP client built directly on BSD sockets.
//
// Design:
// - All protocol logic lives in a synchronous `Session` object that runs on
//   a dedicated serial dispatch queue. This makes command/response sequences
//   naturally serialized without any locking, and guarantees the control
//   connection can never get out of sync.
// - All public methods are `async` and marshal work onto that queue, so
//   callers (SessionManager, TransferManager) can use the client from any
//   context without ever blocking the main thread.
//
// Protocol details handled correctly (RFC 959):
// - Multi-line server responses: a response line whose 4th character is
//   "-" is a continuation line; the reply ends on the first line whose
//   4th character is not "-" (typically a space).
// - Passive mode (PASV) for all data transfers.
// - Timeouts on all socket reads and writes, so a stalled server can't
//   hang the app.

final class FTPClient: @unchecked Sendable {

    // MARK: Types

    struct Configuration {
        let host: String
        let port: Int
        let username: String
        let password: String
    }

    typealias ProgressHandler = (Int64, Int64?) -> Void

    // MARK: Private state (only accessed on the IO queue)

    private let configuration: Configuration
    private var session: Session?

    // MARK: Init

    init(host: String, port: Int, username: String, password: String) {
        self.configuration = Configuration(
            host: host,
            port: port,
            username: username,
            password: password
        )
    }

    // MARK: Public API

    /// Connects to the server, reads the greeting, and logs in.
    func connect() async throws {
        try await onQueue {
            _ = try self.openSession()
        }
    }

    /// Sends QUIT and closes the connection.
    func disconnect() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            ioQueue.async {
                self.session?.quit()
                self.session = nil
                continuation.resume()
            }
        }
    }

    /// Lists the contents of the current directory.
    func list() async throws -> [RemoteEntry] {
        try await onQueue {
            try self.withSession {
                try $0.list()
            }
        }
    }

    /// Changes the current working directory on the server.
    func changeDirectory(to path: String) async throws {
        try await onQueue {
            try self.withSession {
                try $0.changeDirectory(to: path)
            }
        }
    }

    /// Creates a new directory on the server.
    func makeDirectory(at path: String) async throws {
        try await onQueue {
            try self.withSession {
                try $0.makeDirectory(at: path)
            }
        }
    }

    /// Deletes a file or directory on the server.
    func delete(at path: String, isDirectory: Bool) async throws {
        try await onQueue {
            try self.withSession {
                try $0.delete(at: path, isDirectory: isDirectory)
            }
        }
    }

    /// Renames a file or directory on the server.
    func rename(from fromPath: String, to toPath: String) async throws {
        try await onQueue {
            try self.withSession {
                try $0.rename(from: fromPath, to: toPath)
            }
        }
    }

    /// Streams the contents of a local file to the server.
    func upload(from localURL: URL, to remotePath: String, onProgress: @escaping ProgressHandler) async throws {
        try await onQueue {
            try self.withSession {
                try $0.upload(from: localURL, to: remotePath, onProgress: onProgress)
            }
        }
    }

    /// Streams the contents of a remote file to a local file.
    func download(from remotePath: String, to localURL: URL, onProgress: @escaping ProgressHandler) async throws {
        try await onQueue {
            try self.withSession {
                try $0.download(from: remotePath, to: localURL, onProgress: onProgress)
            }
        }
    }

    // MARK: Private

    /// Runs a synchronous block of work on the IO queue and bridges the
    /// result (or thrown error) back to the caller.
    private func onQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            ioQueue.async {
                do {
                    let result = try work()
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func withSession<T>(_ work: (Session) throws -> T) throws -> T {
        let session = try openSession()
        return try work(session)
    }

    private func openSession() throws -> Session {
        if let session {
            return session
        }

        let session = try Session(configuration: configuration)
        self.session = session
        return session
    }
}

// MARK: - Session

/// A single control connection to an FTP server, plus the logic for
/// passive data connections, transfers, and listing parsing.
///
/// Instances of this type are only ever created and accessed on the
/// client's serial IO queue, so no synchronization is needed.
final class Session {
    private let configuration: FTPClient.Configuration
    private var controlFD: Int32 = -1
    private var readBuffer = Data()

    // MARK: Lifecycle

    init(configuration: FTPClient.Configuration) throws {
        self.configuration = configuration

        controlFD = try Session.openConnection(to: configuration.host, on: configuration.port)

        do {
            // The server sends its greeting immediately. The greeting may
            // span multiple lines, each beginning with the reply code.
            _ = try readReply()
            try login()
        } catch {
            Session.closeSocket(controlFD)
            controlFD = -1
            throw error
        }
    }

    deinit {
        if controlFD >= 0 {
            write("QUIT")
        }
        Session.closeSocket(controlFD)
        controlFD = -1
    }

    func quit() {
        guard controlFD >= 0 else { return }
        write("QUIT")
        _ = try? readReply()
        Session.closeSocket(controlFD)
        controlFD = -1
    }

    // MARK: Login

    /// Performs the USER/PASS login sequence and sets up the session.
    func login() throws {
        let userResponse = try command("USER \(configuration.username)", expecting: [331, 230])
        // A code of 230 means the server is ready for authentication
        // without even asking for a password (rare, but some servers do it).
        if userResponse.hasPrefix("230") {
            try finishLogin()
            return
        }

        _ = try command("PASS \(configuration.password)", expecting: [230])

        try finishLogin()
    }

    private func finishLogin() throws {
        // Ensure all transfers are done in binary mode.
        _ = try command("TYPE I", expecting: [200])
    }

    // MARK: Commands

    /// Lists the contents of the current directory.
    func list() throws -> [RemoteEntry] {
        let listing = try withPassiveTransfer("LIST") { fd in
            // The server sends the listing on the data connection,
            // then closes it. Read until the connection is closed.
            try readData(from: fd)
        }

        return parseListing(listing)
    }

    /// Changes the current working directory on the server.
    func changeDirectory(to path: String) throws {
        _ = try command("CWD \(path)", expecting: [250])
    }

    /// Creates a new directory on the server.
    func makeDirectory(at path: String) throws {
        _ = try command("MKD \(path)", expecting: [257])
    }

    /// Deletes a file or directory on the server.
    func delete(at path: String, isDirectory: Bool) throws {
        let request = isDirectory ? "RMD \(path)" : "DELE \(path)"
        _ = try command(request, expecting: [250])
    }

    /// Renames a file or directory on the server.
    func rename(from fromPath: String, to toPath: String) throws {
        _ = try command("RNFR \(fromPath)", expecting: [350])
        _ = try command("RNTO \(toPath)", expecting: [250])
    }

    // MARK: File transfers

    /// Streams the contents of a local file to the server.
    func upload(from localURL: URL, to remotePath: String, onProgress: @escaping FTPClient.ProgressHandler) throws {
        try withPassiveTransfer("STOR \(remotePath)") { fd in
            // Read the local file in chunks and send it on the data
            // connection. When done, close the data connection so the
            // server knows the file is complete, then wait for the
            // final response on the control connection.
            let handle: FileHandle
            do {
                handle = try FileHandle(forReadingFrom: localURL)
            } catch {
                throw FTPError.localFileError(error.localizedDescription)
            }
            defer { try? handle.close() }

            var sent: Int64 = 0
            let total = Session.fileSize(at: localURL)

            while true {
                guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
                try writeData(chunk, to: fd)
                sent += Int64(chunk.count)
                onProgress(sent, total)
            }
        }
    }

    /// Streams the contents of a remote file to a local file.
    func download(from remotePath: String, to localURL: URL, onProgress: @escaping FTPClient.ProgressHandler) throws {
        // Ask the server for the file size, if supported, so we can
        // report meaningful progress.
        let total = remoteFileSize(remotePath)

        try withPassiveTransfer("RETR \(remotePath)") { fd in
            // Create (or truncate) the local file and write the incoming
            // data to it. The server closes the data connection when the
            // transfer is complete.
            guard FileManager.default.createFile(atPath: localURL.path, contents: nil) else {
                throw FTPError.localFileError("Could not create file at \(localURL.path)")
            }

            let handle: FileHandle
            do {
                handle = try FileHandle(forWritingTo: localURL)
            } catch {
                throw FTPError.localFileError(error.localizedDescription)
            }
            defer { try? handle.close() }

            var received: Int64 = 0

            while true {
                let chunk = try readData(from: fd)
                if chunk.isEmpty { break } // EOF: server closed the data connection

                do {
                    try handle.write(contentsOf: chunk)
                } catch {
                    throw FTPError.localFileError(error.localizedDescription)
                }

                received += Int64(chunk.count)
                onProgress(received, total)
            }
        }
    }

    // MARK: Private - control connection

    /// Sends a command and reads a (possibly multi-line) response,
    /// verifying that the reply code is one of the expected codes.
    /// Returns the full response text.
    private func command(_ request: String, expecting expectedCodes: [Int]) throws -> String {
        write(request)

        let response = try readReply()

        let responseCode = Int(String(response.prefix(3))) ?? 0
        guard expectedCodes.contains(responseCode) else {
            if responseCode == 530 || responseCode == 332 || responseCode == 431 {
                // Authentication or account problems.
                throw FTPError.authenticationFailed(response)
            }
            throw FTPError.serverError(response)
        }

        return response
    }

    /// Reads a single response, handling multi-line replies per
    /// RFC 959: a reply continues for as long as the 4th character of
    /// each line is "-", and ends on the first line whose 4th character
    /// is not "-".
    private func readReply() throws -> String {
        var lines: [String] = []

        while true {
            let line = try readLine()
            lines.append(line)

            let isFinal = line.count < 4 || line[line.index(line.startIndex, offsetBy: 3)] != "-"
            if isFinal {
                break
            }
        }

        return lines.joined(separator: "\n")
    }

    /// Best effort: read and discard any response the server may have
    /// sent while we were tearing down a failed transfer, so the control
    /// connection doesn't get out of sync for subsequent commands.
    private func discardPendingResponses() {
        // Wait up to 2 seconds for data.
        var descriptor = pollfd(fd: controlFD, events: 1, revents: 0)
        let result = poll(&descriptor, 1, 2000)
        guard result > 0 else { return }

        // Read and discard response lines until a complete response has
        // been consumed (or the connection goes quiet).
        while true {
            do {
                let line = try readLine()
                let isFinal = line.count < 4 || line[line.index(line.startIndex, offsetBy: 3)] != "-"
                if isFinal { break }
            } catch {
                return
            }
        }
    }

    // MARK: Private - passive data connections

    /// Opens a passive data connection, sends the given command (e.g.
    /// "LIST" or "STOR file"), verifies the server's "about to transfer"
    /// response, runs the provided body to move data over the connection,
    /// then waits for the "transfer complete" response.
    private func withPassiveTransfer<T>(_ request: String, expecting expectedCodes: [Int] = [125, 150], body: (Int32) throws -> T) throws -> T {
        // Enter passive mode and ask for the data connection address.
        let pasvResponse = try command("PASV", expecting: [227])
        let (host, port) = try parsePassiveMode(pasvResponse)

        // Open the data connection.
        let dataFD = try Session.openConnection(to: host, on: port)

        do {
            // Start the transfer and check for the "about to open data
            // connection" preliminary reply.
            _ = try command(request, expecting: expectedCodes)

            let result = try body(dataFD)

            // Close the data connection so the server knows we're done,
            // then read the final response.
            Session.closeSocket(dataFD)

            let completion = try readReply()
            let completionCode = Int(String(completion.prefix(3))) ?? 0
            guard completionCode == 226 || completionCode == 250 else {
                throw FTPError.transferFailed(completion)
            }

            return result
        } catch {
            // The server may have sent a final response (426/552/etc.)
            // on the control connection while we were tearing down.
            // Discard it so the connection doesn't get out of sync.
            Session.closeSocket(dataFD)
            discardPendingResponses()
            throw error
        }
    }

    /// Reads the remote file size, if the server supports the SIZE
    /// command. Returns nil when unknown.
    private func remoteFileSize(_ path: String) -> Int64? {
        do {
            let response = try command("SIZE \(path)", expecting: [213])
            // 213 = "File status okay. Size is <number>."
            let fields = response.split(separator: " ", omittingEmptySubsequences: true)
            if let first = fields.dropFirst().first, let size = Int64(first) {
                return size
            }
            return nil
        } catch {
            // SIZE not supported; progress will be shown without a total.
            return nil
        }
    }

    // MARK: Private - low-level I/O

    /// Writes a command line (with CRLF) to the control connection.
    private func write(_ text: String) {
        var payload = Data((text + "\r\n").utf8)
        while !payload.isEmpty {
            let written = payload.withUnsafeBytes { pointer in
                send(controlFD, pointer.baseAddress, payload.count, 0)
            }
            if written <= 0 {
                if errno == EINTR { continue }
                break
            }
            payload = payload.advanced(by: written)
        }
    }

    private func writeData(_ data: Data, to file: Int32) throws {
        var payload = data
        while !payload.isEmpty {
            let written = payload.withUnsafeBytes { pointer in
                send(file, pointer.baseAddress, payload.count, 0)
            }
            if written <= 0 {
                let message = String(cString: strerror(errno))
                throw FTPError.transferFailed("Write failed: \(message)")
            }
            payload = payload.advanced(by: written)
        }
    }

    private func readData(from file: Int32) throws -> Data {
        var output = Data()

        let bufferSize = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }

        while true {
            let bytesRead = read(file, buffer, bufferSize)

            if bytesRead == 0 {
                break // EOF: server closed the data connection
            }
            if bytesRead < 0 {
                if errno == EINTR { continue }
                let message = String(cString: strerror(errno))
                throw FTPError.transferFailed("Read failed: \(message)")
            }

            output.append(contentsOf: UnsafeBufferPointer(start: buffer, count: bytesRead))
        }

        return output
    }

    private func readLine() throws -> String {
        while true {
            if let newlineIndex = readBuffer.firstIndex(of: 0x0A) {
                var line = readBuffer.subdata(in: readBuffer.startIndex..<newlineIndex)
                readBuffer.removeSubrange(readBuffer.startIndex...newlineIndex)
                if line.last == 0x0D {
                    line.removeLast()
                }
                return String(decoding: line, as: UTF8.self)
            }

            var chunk = [UInt8](repeating: 0, count: 4096)
            let bytesRead = read(controlFD, &chunk, 4096)
            if bytesRead < 0 {
                let message = String(cString: strerror(errno))
                throw FTPError.connectionFailed(message)
            }
            if bytesRead == 0 {
                throw FTPError.notConnected
            }
            readBuffer.append(contentsOf: chunk.prefix(bytesRead))
        }
    }

    // MARK: Private - helpers

    private static func fileSize(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return values?.fileSize.flatMap { Int64($0) }
    }

    private static func openConnection(to host: String, on port: Int) throws -> Int32 {
        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: 0,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )

        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &result)
        guard status == 0 else {
            let message = String(cString: gai_strerror(status))
            throw FTPError.connectionFailed(message)
        }

        defer { freeaddrinfo(result) }

        var lastError: String?

        var iterator = result
        while let pointer = iterator {
            let fd = socket(pointer.pointee.ai_family, pointer.pointee.ai_socktype, 0)
            if fd >= 0 {
                setSocketOptions(fd)

                if connect(fd, pointer.pointee.ai_addr, pointer.pointee.ai_addrlen) == 0 {
                    return fd
                }

                lastError = String(cString: strerror(errno))
                Session.closeSocket(fd)
            }

            iterator = pointer.pointee.ai_next
        }

        throw FTPError.connectionFailed(lastError ?? "Unknown error")
    }

    private static func setSocketOptions(_ file: Int32) {
        // Don't kill the app with SIGPIPE if the server hangs up.
        var flag: Int32 = 1
        setsockopt(file, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(Int32(MemoryLayout<Int32>.size)))

        // Fail (rather than hang) if the server stops responding.
        var timeout = timeval()
        timeout.tv_sec = socketTimeoutSeconds
        timeout.tv_usec = 0
        setsockopt(file, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(file, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        // Disable Nagle's algorithm for lower-latency transfers.
        var nodelay: Int32 = 1
        setsockopt(file, IPPROTO_TCP, TCP_NODELAY, &nodelay, socklen_t(Int32(MemoryLayout<Int32>.size)))
    }

    private static func closeSocket(_ file: Int32) {
        shutdown(file, SHUT_WR)
        close(file)
    }

    /// Parses a passive mode response:
    /// "227 Entering Passive Mode (h1,h2,h3,h4,p1,p2)"
    private func parsePassiveMode(_ response: String) throws -> (host: String, port: Int) {
        guard let openParen = response.firstIndex(of: "("),
              let closeParen = response.firstIndex(of: ")"),
              openParen < closeParen else {
            throw FTPError.invalidResponse("Could not parse passive mode address from response: \(response)")
        }

        let addressParameters = response[response.index(after: openParen)..<closeParen]
        let fields = addressParameters.split(separator: ",", omittingEmptySubsequences: false)

        guard fields.count == 6 else {
            throw FTPError.invalidResponse("Could not parse passive mode address from response: \(response)")
        }

        let host = fields[0..<4].map { String($0) }.joined(separator: ".")

        guard let highByte = Int(fields[4]), let lowByte = Int(fields[5]) else {
            throw FTPError.invalidResponse("Could not parse passive mode port from response: \(response)")
        }

        let port = highByte * 256 + lowByte
        guard (0...65535).contains(port) else {
            throw FTPError.invalidResponse("Could not parse passive mode port from response: \(response)")
        }

        return (host, port)
    }
}

// MARK: - Listing parsing

extension Session {
    /// Parses a directory listing.
    ///
    /// Supports two formats:
    /// - Unix `ls -l` style: "drwxr-xr-x 2 user group 4096 Jan 1 12:00 name"
    ///   (the name may contain spaces, so everything after the 8th
    ///   whitespace-separated field is the name)
    /// - Windows/DOS style: "01-01-2020 12:00PM <DIR> name" or
    ///   "01-01-2020 12:00PM 1234 name" (common variants)
    fileprivate func parseListing(_ data: Data) -> [RemoteEntry] {
        guard let listing = String(data: data, encoding: .utf8) else {
            return []
        }

        var entries: [RemoteEntry] = []

        let lines = listing.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if let entry = parseUnixListingLine(line) {
                entries.append(entry)
            } else if let entry = parseDOSListingLine(line) {
                entries.append(entry)
            }
        }

        return entries
    }

    /// Splits a listing line into a fixed number of whitespace-separated
    /// fields plus the remainder (which may contain spaces).
    private func splitListingLine(_ line: String, fieldCount: Int) -> (fields: [String], remainder: String) {
        var fields: [String] = []
        var scanIndex = line.startIndex

        for _ in 0..<fieldCount {
            // Skip whitespace.
            while scanIndex < line.endIndex, line[scanIndex].isWhitespace {
                scanIndex = line.index(after: scanIndex)
            }

            guard scanIndex < line.endIndex else {
                break
            }

            // Read a field.
            let fieldStart = scanIndex
            while scanIndex < line.endIndex, !line[scanIndex].isWhitespace {
                scanIndex = line.index(after: scanIndex)
            }
            fields.append(String(line[fieldStart..<scanIndex]))
        }

        // Skip whitespace and take the remainder.
        while scanIndex < line.endIndex, line[scanIndex].isWhitespace {
            scanIndex = line.index(after: scanIndex)
        }
        let remainder = String(line[scanIndex...])
        return (fields, remainder)
    }

    /// Unix `ls -l` format:
    /// permissions links owner group size month day time name
    private func parseUnixListingLine(_ line: String) -> RemoteEntry? {
        let (fields, remainder) = splitListingLine(line, fieldCount: 8)

        // The first field must look like a permissions string
        // ("-rw-r--r--", "drwxr-xr-x", "lrwxrwxrwx", etc.).
        guard fields.count == 8, fields[0].count == 10, "-dlswpbcr".contains(fields[0].first ?? " ") else {
            return nil
        }

        let isDirectory = fields[0].first == "d"

        // Skip "." and ".."
        guard !remainder.isEmpty, remainder != ".", remainder != ".." else {
            return nil
        }

        let size = Int(fields[4])

        let modified = parseListingDate(month: fields[5], day: fields[6], timeOrYear: fields[7])

        return RemoteEntry(
            name: remainder,
            kind: isDirectory ? .directory : .file,
            size: size,
            modified: modified
        )
    }

    /// Windows/DOS listing format. The most common variant is
    /// "date time <SIZE|<DIR>> name".
    private func parseDOSListingLine(_ line: String) -> RemoteEntry? {
        let (fields, remainder) = splitListingLine(line, fieldCount: 3)

        guard fields.count == 3 else { return nil }

        let dateText = fields[0]
        let timeText = fields[1]
        let sizeOrDIR = fields[2]

        guard looksLikeDate(dateText), looksLikeTime(timeText) else { return nil }

        if sizeOrDIR.uppercased() == "<DIR>" {
            guard !remainder.isEmpty, remainder != ".", remainder != ".." else { return nil }
            return RemoteEntry(
                name: remainder,
                kind: .directory,
                size: nil,
                modified: parseDOSDate(date: dateText, time: timeText)
            )
        } else {
            guard let size = Int(sizeOrDIR), !remainder.isEmpty else { return nil }
            return RemoteEntry(
                name: remainder,
                kind: .file,
                size: size,
                modified: parseDOSDate(date: dateText, time: timeText)
            )
        }
    }

    private func looksLikeDate(_ field: String) -> Bool {
        // Matches forms like "01-01-2020", "1/1/2020", "01-Jan-2020".
        guard let first = field.first, first.isNumber else { return false }

        let separators: Set<Character> = ["-", "/", "."]
        let parts = field.split(whereSeparator: { separators.contains($0) })
        return parts.count >= 3 && parts.allSatisfy { !$0.isEmpty }
    }

    private func looksLikeTime(_ field: String) -> Bool {
        // Matches forms like "12:00PM", "12:00", "1:02:03PM".
        let parts = field.split(separator: ":", omittingEmptySubsequences: true)
        guard parts.count == 2 || parts.count == 3 else { return false }
        guard let first = Int(parts[0]), first < 24 else { return false }
        return true
    }

    /// Parses a Unix listing date. The listing omits the year for recent
    /// files; if the parsed date is more than 6 months in the future,
    /// it must be from the previous year.
    private func parseListingDate(month: String, day: String, timeOrYear: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")

        if timeOrYear.contains(":") {
            formatter.dateFormat = "MMM d HH:mm"
            var date = formatter.date(from: "\(month) \(day) \(timeOrYear)") ?? Date()

            // If the date is in the future, it's from last year.
            if date > Date().addingTimeInterval(365 * 24 * 60 * 60) {
                let lastYear = Calendar.current.component(.year, from: Date()) - 1
                if let previous = formatter.date(from: "\(month) \(day) \(timeOrYear) \(lastYear)") {
                    date = previous
                }
            }
            return date
        } else {
            formatter.dateFormat = "MMM d yyyy"
            return formatter.date(from: "\(month) \(day) \(timeOrYear)")
        }
    }

    /// Parses a DOS listing date: "01-01-2020" plus a time like "12:00PM".
    private func parseDOSDate(date: String, time: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")

        // Try the common date/time combinations.
        let dateFormats = ["MM-dd-yy", "MM-dd-yyyy", "dd-MMM-yy", "M/d/yy", "M/d/yyyy", "dd-MM-yyyy", "yyyy-MM-dd"]
        let timeFormats = ["hh:mm", "hh:mm:ss", "hh:mma", "hh:mm:ssa", "h:mm", "h:mm:ss", "h:mma", "h:mm:ssa"]

        for timeFormat in timeFormats {
            for dateFormat in dateFormats {
                formatter.dateFormat = "\(dateFormat) \(timeFormat)"
                if let parsed = formatter.date(from: "\(date) \(time)") {
                    return parsed
                }
            }
        }

        return nil
    }
}
