#if DEBUG
import Foundation
import NotesMDCore

/// Screenshots on the Simulator, without a GitHub token: sample notes in a sample repository,
/// opened on a given screen. Nothing syncs. Debug builds only.
///
///   xcrun simctl launch <sim> cl.urcalab.notesmd -screenshot folders|notes|editor|editing|settings
enum ScreenshotMode {
    static var shot: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-screenshot"), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    static let repository = GitHubRepository(owner: "urcalab", name: "notes", isPrivate: true, defaultBranch: "main")

    /// Writes the sample notes into `folder`, with dates spread like a real list.
    static func seed(_ folder: URL) -> URL {
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        try? fm.createDirectory(at: folder.appendingPathComponent("Viajes"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: folder.appendingPathComponent("Trabajo"), withIntermediateDirectories: true)
        let notes: [(String, String, TimeInterval)] = [
            ("Ideas para el blog.md", guide, -600),
            ("Compras.md", "# Compras\n\n- [x] Café\n- [ ] Pan amasado\n- [ ] Paltas\n- [ ] Detergente\n", -3 * 3600),
            ("Reunión con Tribu.md", "# Reunión con Tribu\n\nRevisar el **onboarding** y la página de precios.\n", -26 * 3600),
            ("Libros 2027.md", "# Libros 2027\n\n1. *El infinito en un junco*\n2. *Patria*\n", -4 * 86400),
            ("Recetas.md", "# Recetas\n\nPastel de choclo de la abuela, con albahaca.\n", -12 * 86400),
            ("Viajes/Chiloé.md", "# Chiloé\n\nIglesias de madera y curanto en hoyo.\n", -2 * 86400),
            ("Viajes/Atacama.md", "# Atacama\n\nGeysers del Tatio al amanecer.\n", -40 * 86400),
            ("Trabajo/Roadmap.md", "# Roadmap\n\n- Sync con GitHub\n- App de iOS\n", -5 * 3600),
        ]
        for (path, text, age) in notes {
            let url = folder.appendingPathComponent(path)
            try? Data(text.utf8).write(to: url)
            try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: age)], ofItemAtPath: url.path)
        }
        return folder.appendingPathComponent("Ideas para el blog.md")
    }

    static let guide = """
    # Ideas para el blog

    Escribir sobre cómo uso **Notes MD** con *GitHub*: las notas viven en un repo y se sincronizan solas entre el Mac y el iPhone.

    ## Temas

    - Por qué Markdown y no un formato cerrado
    - Sincronizar con git sin pensar en git
    \t- Conflictos: se guardan las dos versiones

    ### Pendientes

    - [x] Elegir el nombre
    - [ ] Escribir el primer borrador
    - [ ] Pedirle feedback a Camila

    > Lo mejor de un archivo de texto es que dura para siempre.

    Más en [urcalab.com](https://urcalab.com) y un poco de `código` para terminar.
    """
}
#endif
