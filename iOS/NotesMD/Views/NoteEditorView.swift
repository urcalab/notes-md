import NotesMDCore
import SwiftUI

/// One note, full screen, as in Notes.
struct NoteEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let repository: GitHubRepository
    let folder: URL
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
            let controller = NoteEditorController(note: note, folder: folder)
            controller.deviceName = model.deviceName
            controller.onSave = { [model, repository] in model.syncSoon(repository) }
            model.editorDidOpen(controller)
            self.controller = controller
            // A new note starts with the keyboard up, like Notes.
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
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if let url = controller.fileURL {
                    ShareLink(item: url)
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
