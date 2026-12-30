import Foundation

// One program: a window when opened, a command-line tool when given a command.
let words = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn") }
if let first = words.first, !(first.hasPrefix("-NS") || first.hasPrefix("-Apple")) { exit(commandLine(words)) }
CableTestApp.main()
