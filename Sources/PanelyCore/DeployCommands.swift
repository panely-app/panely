import Foundation

/// A command a server project can run in one click, e.g. pull and rebuild. It runs in the project's folder on the server.
public struct DeployCommand: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var command: String
    public var icon: String
    /// Ask "are you sure?" before running it, for commands that change the server.
    public var confirm: Bool

    public init(id: String = UUID().uuidString, title: String, command: String, icon: String = "terminal", confirm: Bool = false) {
        self.id = id
        self.title = title
        self.command = command
        self.icon = icon
        self.confirm = confirm
    }

    private enum CodingKeys: String, CodingKey { case id, title, command, icon, confirm }

    /// A saved command from before `confirm` existed loads without a question, as it always ran.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        command = try container.decode(String.self, forKey: .command)
        icon = try container.decodeIfPresent(String.self, forKey: .icon) ?? "terminal"
        confirm = try container.decodeIfPresent(Bool.self, forKey: .confirm) ?? false
    }

    /// What a project offers until its commands are edited.
    public static let defaults: [DeployCommand] = [
        DeployCommand(id: "pull-rebuild", title: "Pull + Rebuild", command: "git pull && docker compose up -d --build",
                      icon: "arrow.down.circle", confirm: true),
        DeployCommand(id: "status", title: "Status", command: "docker compose ps", icon: "list.bullet.rectangle"),
        DeployCommand(id: "logs", title: "Logs", command: "docker compose logs --tail 100 -f", icon: "text.alignleft"),
    ]
}
