import Darwin
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
guard let executable = arguments.first, executable.hasPrefix("/") else { exit(64) }

let room = Process()
let input = Pipe()
let commands = input.fileHandleForWriting
guard fcntl(commands.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { exit(74) }
room.executableURL = URL(fileURLWithPath: executable)
room.arguments = Array(arguments.dropFirst())
room.standardInput = input
room.standardOutput = FileHandle.standardOutput
room.standardError = FileHandle.standardError

do { try room.run() }
catch {
    FileHandle.standardError.write(Data("Could not launch the Eden room.\n".utf8))
    exit(69)
}

// Eden treats an empty command stream as idle. Translate loss of the
// Studio pipe, including an unexpected parent exit, into its quit command.
var parent = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN | POLLHUP), revents: 0)
while room.isRunning {
    let result = Darwin.poll(&parent, 1, 250)
    if result > 0 || (result < 0 && errno != EINTR) { break }
}

if room.isRunning {
    try? commands.write(contentsOf: Data("q\n".utf8))
}
try? commands.close()

let clock = ContinuousClock()
func waitForExit(_ interval: Duration) {
    let deadline = clock.now + interval
    while room.isRunning && clock.now < deadline { Thread.sleep(forTimeInterval: 0.05) }
}
waitForExit(.seconds(2))
if room.isRunning {
    room.terminate()
    waitForExit(.seconds(1))
}
if room.isRunning { Darwin.kill(room.processIdentifier, SIGKILL) }
room.waitUntilExit()
exit(room.terminationStatus)
