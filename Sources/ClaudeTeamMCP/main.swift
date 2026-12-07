import Foundation
import ClaudeTeamCore

// MCP stdio server; mọi lời gọi chuyển sang app qua Unix socket ($CLAUDETEAM_SOCK).
setvbuf(stdout, nil, _IOLBF, 0)
let server: MCPServer
do {
    server = MCPServer(client: try AppSocketClient.fromEnvironment())
} catch {
    server = MCPServer(clientError: error.localizedDescription)
}
server.run()
