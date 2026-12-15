import PanelyCore
import SwiftUI

/// The "SSH Server…" page of the Add Project panel: a project whose folder is on a server.
struct AddSSHProjectForm: View {
    @Environment(\.palette) private var p
    @ObservedObject var workspace: Workspace
    let back: () -> Void
    @State private var host = ""
    @State private var path = "~"
    @FocusState private var focus: Field?
    private enum Field { case host, path }
    /// Names from `~/.ssh/config`, offered as a menu next to the host field.
    private let known = SSHConfig.userHosts()

    private var trimmedHost: String { host.trimmingCharacters(in: .whitespaces) }
    private var hostValid: Bool { SSHCommand.isValidHost(trimmedHost) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "network").font(.system(size: 16)).foregroundStyle(p.dim)
                Text("Add SSH Project").font(.system(size: 17)).foregroundStyle(p.text)
                Spacer()
                IconButton(systemName: "xmark") { workspace.showAddProject = false }.help("Close (Esc)")
            }
            .padding(.leading, 16).padding(.trailing, 10).frame(height: 52)
            Rectangle().fill(p.border).frame(height: 1)

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    label("Server")
                    HStack(spacing: 8) {
                        field("user@host, or a name from ~/.ssh/config", text: $host, focus: .host)
                        if !known.isEmpty {
                            Menu {
                                ForEach(known, id: \.self) { name in Button(name) { host = name } }
                            } label: {
                                Image(systemName: "list.bullet").foregroundStyle(p.dim)
                            }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .help("Hosts from ~/.ssh/config")
                        }
                    }
                    if !host.isEmpty && !hostValid {
                        Text("That is not a valid host name.").font(.system(size: 12)).foregroundStyle(p.danger)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    label("Folder on the server")
                    field("~/apps/myproject", text: $path, focus: .path)
                }
                Text("Connects with your SSH key or ssh-agent. Each tab logs in there, and Source Control runs git on the server.")
                    .font(.system(size: 12)).foregroundStyle(p.dim).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)

            Rectangle().fill(p.border).frame(height: 1)
            HStack(spacing: 8) {
                button("Back", enabled: true, action: back)
                Spacer()
                button("Add Project", enabled: hostValid, action: add)
            }
            .padding(10)
        }
        .onAppear { focus = .host }
        .onKeyPress(.escape) { workspace.showAddProject = false; return .handled }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(p.dim)
    }

    private func field(_ placeholder: String, text: Binding<String>, focus target: Field) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain).font(.system(size: 14)).foregroundStyle(p.text)
            .focused($focus, equals: target)
            .onSubmit(add)
            .padding(.horizontal, 10).frame(height: 34)
            .background(p.selected).clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private func button(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13))
                .foregroundStyle(enabled ? p.text : p.dim.opacity(0.6))
                .padding(.horizontal, 14).frame(height: 30)
                .background(p.selected.opacity(enabled ? 1 : 0.5))
                .clipShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func add() {
        guard hostValid else { return }
        workspace.addRemoteProject(host: trimmedHost, path: path)
    }
}
