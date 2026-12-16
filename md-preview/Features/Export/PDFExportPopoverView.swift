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
            setting(L("Appearance"), L("Light Paper"), L("Current Theme"), selection: $options.currentTheme)
            setting(L("Page Scale"), "100%", "90%", selection: $options.compact)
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
        .padding(.horizontal, 28)
        .padding(.top, 14)
        .padding(.bottom, 20)
        .frame(width: 306)
        .onChange(of: options) { _, value in value.save() }
    }

    private func setting(_ title: String, _ first: String, _ second: String, selection: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            PDFSegments(labels: [first, second], selection: selection)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PDFSegments: NSViewRepresentable {
    let labels: [String]
    @Binding var selection: Bool

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: labels, trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Coordinator.select(_:)))
        control.segmentDistribution = .fillEqually
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        control.selectedSegment = selection ? 1 : 0
    }

    final class Coordinator: NSObject {
        let selection: Binding<Bool>

        init(selection: Binding<Bool>) { self.selection = selection }

        @objc func select(_ sender: NSSegmentedControl) {
            selection.wrappedValue = sender.selectedSegment == 1
        }
    }
}
