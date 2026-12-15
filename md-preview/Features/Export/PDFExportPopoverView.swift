import SwiftUI

struct PDFExportPopoverView: View {
    @State private var options = PDFExportOptions.read()
    let export: (PDFExportOptions) -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text(L("Export as PDF…"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Appearance"))
                Picker(L("Appearance"), selection: $options.currentTheme) {
                    Text(L("Light Paper")).tag(false)
                    Text(L("Current Theme")).tag(true)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Page Scale"))
                Picker(L("Page Scale"), selection: $options.compact) {
                    Text(verbatim: "100%").tag(false)
                    Text(verbatim: "90%").tag(true)
                }
            }
            Button { export(options) } label: {
                Label(L("Export PDF…"), systemImage: "arrow.down.doc")
                    .font(.system(size: 13, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            .keyboardShortcut(.defaultAction)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .padding(.horizontal, 28)
        .padding(.top, 14)
        .padding(.bottom, 20)
        .frame(width: 306)
        .onChange(of: options) { _, value in value.save() }
    }
}
