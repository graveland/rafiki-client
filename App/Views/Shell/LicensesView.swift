import SwiftUI

/// The licenses of the libraries in the app: one text file each, named after the library, copied
/// into App/Licenses by scripts/licenses.sh.
struct LicensesView: View {
    private let files = (Bundle.main.urls(forResourcesWithExtension: "txt", subdirectory: nil) ?? [])
        .sorted { Self.name($0).localizedStandardCompare(Self.name($1)) == .orderedAscending }

    var body: some View {
        List(files, id: \.self) { file in
            NavigationLink(Self.name(file)) { LicenseTextView(name: Self.name(file), file: file) }
        }
        .navigationTitle("Licenses")
    }

    private static func name(_ file: URL) -> String {
        file.deletingPathExtension().lastPathComponent
    }
}

private struct LicenseTextView: View {
    let name: String
    let file: URL

    var body: some View {
        ScrollView {
            Text((try? String(contentsOf: file, encoding: .utf8)) ?? "The license could not be read.")
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle(name)
    }
}
