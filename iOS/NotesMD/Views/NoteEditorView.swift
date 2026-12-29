import NotesMDCore
import SwiftUI

/// One note, full screen, as in Notes.
struct NoteEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let note: URL?
    @State private var controller: NoteEditorController?

    var body: some View {
        Group {
            if let controller {
                NoteTextViewRepresentable(controller: controller)
                    .ignoresSafeArea(.container, edges: .bottom)
                    .toolbar { toolbar(controller) }
            } else {
                Color.clear
            }
        }
        .background(Color(Theme.background))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let controller {
                model.editorDidOpen(controller)
                return
            }
            guard let folder = note?.deletingLastPathComponent() ?? model.defaultFolderURL() ?? model.repoFolder else { return }
            let controller = NoteEditorController(note: note, folder: folder)
            controller.deviceName = model.deviceName
            controller.onSave = { [model] url in
                model.touchFront(url)
                model.syncSoon()
            }
            controller.onRename = { [model] oldURL, newURL in
                model.renameFront(from: oldURL, to: newURL)
            }
            controller.onDelete = { [model] url in
                model.deleteNote(url)
            }
            model.editorDidOpen(controller)
            self.controller = controller
            if note == nil { DispatchQueue.main.async { controller.beginEditing() } }
            #if DEBUG
            if ScreenshotMode.shot == "editing" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    controller.beginEditing()
                    let text = controller.textView.text as NSString? ?? ""
                    controller.textView.selectedRange = NSRange(location: text.range(of: "Temas").location + 5, length: 0)
                }
            }
            #endif
        }
        .onDisappear {
            if let controller {
                controller.close()
                model.editorDidClose(controller)
            }
        }
        .onChange(of: model.revision) { controller?.reloadIfChanged() }
    }

    @ToolbarContentBuilder
    private func toolbar(_ controller: NoteEditorController) -> some ToolbarContent {
        if !controller.writingIssues.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    controller.reviewNextWritingIssue()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "text.badge.checkmark")
                        Text("\(controller.writingIssues.count)")
                            .font(.footnote.monospacedDigit())
                    }
                }
                .accessibilityLabel("\(controller.writingIssues.count) spelling or grammar issues")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if let url = controller.fileURL {
                    ShareLink(item: url)
                }
                Button {
                    model.writingCheckEnabled.toggle()
                } label: {
                    Label(
                        model.writingCheckEnabled ? "Disable English Checking" : "Enable English Checking",
                        systemImage: "text.badge.checkmark"
                    )
                }
                Button("Delete Note", systemImage: "trash", role: .destructive) {
                    controller.delete()
                    dismiss()
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
        if controller.isEditing {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { controller.endEditing() }
                    .fontWeight(.semibold)
            }
        }
    }
}

struct NoteTextViewRepresentable: UIViewRepresentable {
    let controller: NoteEditorController

    func makeUIView(context: Context) -> NoteTextView {
        controller.textView
    }

    func updateUIView(_ view: NoteTextView, context: Context) {}
}
