import PanelyCore
import SwiftUI

/// The Deploy tab of the Source Control panel: one-click commands for a server project. A click opens a new tab that
/// runs the command in the project's folder on the server; the output stays there and the tab remains a shell.
struct DeployTab: View {
    @Environment(\.palette) private var p
    @ObservedObject var workspace: Workspace
    @State private var editing = false
    @State private var pending: DeployCommand?

    private var project: Project { workspace.currentProject }
    private var commands: [DeployCommand] { workspace.deployCommands(for: project) }

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(commands) { command in
                    if editing { editRow(command) } else { runRow(command) }
                }
                if editing {
                    Button { save(commands + [DeployCommand(title: "New Command", command: "")]) } label: {
                        Label("Add Command", systemImage: "plus").font(.system(size: 13)).foregroundStyle(p.accent)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    if commands != DeployCommand.defaults {
                        Button { save(DeployCommand.defaults) } label: {
                            Text("Reset to Defaults").font(.system(size: 12)).foregroundStyle(p.dim)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Text("Runs on \(project.host ?? "the server") in \(workspace.currentTab?.cwd ?? project.path)")
                    .font(.system(size: 11)).foregroundStyle(p.dim)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            }
            .padding(12)
        }
        .confirmationDialog(
            "Run “\(pending?.title ?? "")” on \(project.host ?? "the server")?",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible
        ) {
            Button("Run") {
                if let command = pending { workspace.runDeploy(command) }
                pending = nil
            }
        } message: {
            Text(pending?.command ?? "")
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Spacer()
                Button(editing ? "Done" : "Edit Commands") { editing.toggle() }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(p.accent)
            }
            .padding(.horizontal, 12).frame(height: 32)
            .background(p.sidebar)
        }
    }

    private func runRow(_ command: DeployCommand) -> some View {
        Button { if command.confirm { pending = command } else { workspace.runDeploy(command) } } label: {
            HStack(spacing: 10) {
                Image(systemName: command.icon).font(.system(size: 14)).foregroundStyle(p.accent).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(command.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.text)
                    Text(command.command).font(.system(size: 11, design: .monospaced)).foregroundStyle(p.dim).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(p.hover).clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(command.command.trimmingCharacters(in: .whitespaces).isEmpty)
        .help("Run in a new tab")
    }

    private func editRow(_ command: DeployCommand) -> some View {
        VStack(spacing: 4) {
            HStack {
                TextField("Title", text: binding(command, \.title)).textFieldStyle(.roundedBorder)
                Button { save(commands.filter { $0.id != command.id }) } label: {
                    Image(systemName: "trash").foregroundStyle(p.dim)
                }
                .buttonStyle(.plain).help("Delete command")
            }
            TextField("Command, e.g. docker compose ps", text: binding(command, \.command))
                .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
            Toggle("Ask before running", isOn: Binding(
                get: { commands.first { $0.id == command.id }?.confirm ?? false },
                set: { value in
                    var all = commands
                    if let i = all.firstIndex(where: { $0.id == command.id }) { all[i].confirm = value; save(all) }
                }
            ))
            .toggleStyle(.checkbox).font(.system(size: 12)).foregroundStyle(p.dim)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8).background(p.hover).clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func binding(_ command: DeployCommand, _ key: WritableKeyPath<DeployCommand, String>) -> Binding<String> {
        Binding(
            get: { commands.first { $0.id == command.id }?[keyPath: key] ?? "" },
            set: { value in
                var all = commands
                if let i = all.firstIndex(where: { $0.id == command.id }) {
                    all[i][keyPath: key] = value
                    save(all)
                }
            }
        )
    }

    private func save(_ all: [DeployCommand]) { workspace.setDeployCommands(all, for: project) }
}
