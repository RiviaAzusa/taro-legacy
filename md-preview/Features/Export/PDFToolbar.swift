import AppKit

extension NSToolbarItem.Identifier {
    static let share = NSToolbarItem.Identifier("Share")
    static let exportPDF = NSToolbarItem.Identifier("ExportPDF")
}

enum PDFToolbar {
    static let actions: [NSToolbarItem.Identifier] = [.exportPDF, .share]

    static func restoredOrder(defaults: UserDefaults = .standard) -> [String]? {
        let key = "MainToolbar.expandedItemIdentifiers"
        let migrated = "Toolbar.DidInsertExportPDFItem"
        let order = defaults.stringArray(forKey: key)
        guard !defaults.bool(forKey: migrated) else { return order }
        defaults.set(true, forKey: migrated)
        guard var saved = order, !saved.contains(NSToolbarItem.Identifier.exportPDF.rawValue) else { return order }
        let index = saved.firstIndex(of: NSToolbarItem.Identifier.share.rawValue) ?? saved.endIndex
        saved.insert(NSToolbarItem.Identifier.exportPDF.rawValue, at: index)
        defaults.set(saved, forKey: key)
        return saved
    }
}
