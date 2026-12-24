import SwiftUI
import UIKit

/// Every open to-do in one list: the daily "what's next" view.
struct TodosView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var cloud: CloudSync
    @State private var newText = ""
    @FocusState private var addFocused: Bool
    @State private var showDone = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Add a to-do", text: $newText)
                        .focused($addFocused)
                        .submitLabel(.done)
                        .onSubmit(add)
                }

                let open = store.openTodos
                let doneToday = store.todosDoneToday
                if open.isEmpty {
                    ContentUnavailableView(doneToday.isEmpty ? "Nothing to do" : "All done",
                                           systemImage: "checkmark.circle",
                                           description: Text("To-dos you mention in a recording show up here."))
                } else {
                    Section {
                        ForEach(open) { item in TodoRow(item: item) }
                            .onDelete { offsets in
                                for i in offsets { store.updateItem(open[i].id) { $0.deleted = true } }
                            }
                    }
                }
                if !doneToday.isEmpty {
                    // Checked something by mistake? It stays here for the day.
                    Section {
                        DisclosureGroup("Done today (\(doneToday.count))", isExpanded: $showDone) {
                            ForEach(doneToday) { item in TodoRow(item: item) }
                        }
                    }
                }
            }
            .animation(.default, value: store.items)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("To-dos")
            .refreshable { await cloud.sync() }
        }
    }

    private func add() {
        store.addTodo(newText)
        newText = ""
        addFocused = true
    }
}

/// One to-do: check it off, tap the text to edit it.
struct TodoRow: View {
    @EnvironmentObject private var store: Store
    let item: SpaceItem
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                store.updateItem(item.id) { $0.done.toggle() }
            } label: {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(item.done ? Color.green : Color.secondary)
                    .font(.title3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.done ? "Mark as not done" : "Mark as done")
            if editing {
                TextField("", text: $text, axis: .vertical)
                    .focused($focused)
                    .onAppear { focused = true }
                    .onSubmit { commit() }
                    .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
                Button("Done") { commit() }.font(.caption)
            } else {
                // A single tap on the text edits it in place.
                Text(item.text)
                    .strikethrough(item.done)
                    .foregroundStyle(item.done ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { startEditing() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Edit")
            }
        }
        .contextMenu {
            Button { startEditing() } label: { Label("Edit", systemImage: "pencil") }
            if let jid = item.journalID, store.journal(jid) != nil {
                Text("From: \(store.journal(jid)?.displayTitle ?? "")")
            }
            Button(role: .destructive) { store.updateItem(item.id) { $0.deleted = true } } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func startEditing() {
        text = item.text
        editing = true
    }

    private func commit() {
        guard editing else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { store.updateItem(item.id) { $0.text = t } }
        editing = false
    }
}
