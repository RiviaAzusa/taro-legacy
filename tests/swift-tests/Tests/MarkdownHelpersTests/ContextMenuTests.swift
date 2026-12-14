import AppKit
import XCTest
@testable import MarkdownHelpers

final class ContextMenuResolutionTests: XCTestCase {
    private let fileURL = URL(fileURLWithPath: "/tmp/notes/entry.md")
    private let folderURL = URL(fileURLWithPath: "/tmp/notes/Folder", isDirectory: true)

    func testFileBlueprintHasExactSectionsAndOrder() {
        let context = ContextMenuContext.sidebarFile(url: fileURL, hasExternalEditor: true)
        let resolved = ContextMenuResolution.resolve(context: context, blueprint: .sidebarFile)

        XCTAssertEqual(resolved.itemIDsBySection, [
            [.openInNewTab, .openInNewWindow, .openWithExternalEditor, .openAs, .togglePinnedTab],
            [.newFile, .newFolder, .rename],
            [.showInFinder, .copyFileContents, .copyPath],
            [.moveToTrash],
        ])
        let external = resolved.sections[0].items[2]
        XCTAssertTrue(external.isEnabled)
        let trash = resolved.sections[3].items[0]
        XCTAssertEqual(trash.spec.shortcut, ContextMenuShortcut("\u{7f}", modifiers: .command))
    }

    func testFileWithoutExternalEditorKeepsActionButDisablesIt() {
        let context = ContextMenuContext.sidebarFile(url: fileURL, hasExternalEditor: false)
        let resolved = ContextMenuResolution.resolve(context: context, blueprint: .sidebarFile)

        XCTAssertFalse(resolved.sections[0].items[2].isEnabled)
        XCTAssertEqual(
            resolved.sections[0].items[3].submenu?.itemIDsBySection,
            [[.noEditorsAvailable]]
        )
        XCTAssertEqual(resolved.sections[0].items[3].submenu?.sections[0].items[0].isEnabled, false)
    }

    func testFolderBlueprintAdaptsFavoriteAndRootStates() {
        let favorite = ContextMenuContext.sidebarFolder(
            url: folderURL,
            isFavorite: false,
            canSetAsRoot: true
        )
        XCTAssertEqual(
            ContextMenuResolution.resolve(context: favorite, blueprint: .sidebarFolder).itemIDsBySection,
            [
                [.newFile, .newFolder, .rename],
                [.setAsRootFolder, .addToFavorites],
                [.showInFinder, .copyPath],
                [.moveToTrash],
            ]
        )

        let currentRoot = ContextMenuContext.sidebarFolder(
            url: folderURL,
            isFavorite: true,
            canSetAsRoot: false
        )
        XCTAssertEqual(
            ContextMenuResolution.resolve(context: currentRoot, blueprint: .sidebarFolder).itemIDsBySection,
            [
                [.newFile, .newFolder, .rename],
                [.removeFromFavorites],
                [.showInFinder, .copyPath],
                [.moveToTrash],
            ]
        )
    }

    func testResolutionDropsEmptySectionsAndCollapsesTheirSeparators() {
        let visibleA = ContextMenuItemSpec(id: .copy, titleKey: "Copy")
        let visibleB = ContextMenuItemSpec(id: .paste, titleKey: "Paste")
        let hidden = ContextMenuItemSpec(
            id: .cut,
            titleKey: "Cut",
            isVisible: { _ in false }
        )
        let blueprint = ContextMenuBlueprint(sections: [
            [],
            [hidden],
            [visibleA],
            [],
            [hidden, hidden],
            [visibleB],
            [],
        ])
        let context = ContextMenuContext(surface: .editorCanvas)

        let resolved = ContextMenuResolution.resolve(context: context, blueprint: blueprint)

        XCTAssertEqual(resolved.itemIDsBySection, [[.copy], [.paste]])
    }

    func testCustomPolicyCanHideAndReorderItemsAndSections() {
        struct Policy: ContextMenuPolicy {
            func makeBlueprint(
                for context: ContextMenuContext,
                defaultBlueprint: ContextMenuBlueprint
            ) -> ContextMenuBlueprint {
                let opening = defaultBlueprint.sections[0].items.filter {
                    $0.id != .openInNewWindow && $0.id != .openWithExternalEditor
                }
                let utilities = defaultBlueprint.sections[2].items.reversed().filter {
                    $0.id != .copyFileContents
                }
                return ContextMenuBlueprint(sections: [
                    defaultBlueprint.sections[3],
                    ContextMenuSection(utilities),
                    ContextMenuSection(opening),
                ])
            }
        }
        let context = ContextMenuContext.sidebarFile(url: fileURL, hasExternalEditor: true)

        let resolved = ContextMenuResolution.resolve(
            context: context,
            blueprint: .sidebarFile,
            policy: Policy()
        )

        XCTAssertEqual(resolved.itemIDsBySection, [
            [.moveToTrash],
            [.copyPath, .showInFinder],
            [.openInNewTab, .openAs, .togglePinnedTab],
        ])
    }

    func testResolutionEvaluatesNestedVisibilityEnablementAndCheckState() {
        let submenu = ContextMenuBlueprint(sections: [[
            ContextMenuItemSpec(id: .copy, titleKey: "Copy", isVisible: { _ in false }),
            ContextMenuItemSpec(id: .paste, titleKey: "Paste", isEnabled: { $0.hasSelection }),
        ]])
        let spec = ContextMenuItemSpec(
            id: .format,
            titleKey: "Format",
            submenu: submenu,
            state: { $0.isFavorite ? .on : .off }
        )
        let context = ContextMenuContext(
            surface: .editorCanvas,
            isFavorite: true,
            hasSelection: false
        )

        let resolved = ContextMenuResolution.resolve(
            context: context,
            blueprint: ContextMenuBlueprint(sections: [[spec]])
        )

        let item = resolved.sections[0].items[0]
        XCTAssertEqual(item.state, .on)
        XCTAssertEqual(item.submenu?.itemIDsBySection, [[.paste]])
        XCTAssertEqual(item.submenu?.sections[0].items[0].isEnabled, false)
    }
}

final class ProjectNavigatorContextMenuTargetTests: XCTestCase {
    func testFileTargetCreatesAlongsideAndRenamesCapturedRow() {
        let target = ProjectNavigatorContextMenuTarget(
            url: URL(fileURLWithPath: "/tmp/notes/Folder/entry.md"),
            isDirectory: false,
            row: 7
        )

        XCTAssertEqual(target.creationFolderURL, URL(fileURLWithPath: "/tmp/notes/Folder", isDirectory: true))
        XCTAssertEqual(target.renameRow, 7)
    }

    func testFolderTargetCreatesInsideAndRenamesCapturedRow() {
        let target = ProjectNavigatorContextMenuTarget(
            url: URL(fileURLWithPath: "/tmp/notes/Folder", isDirectory: true),
            isDirectory: true,
            row: 3
        )

        XCTAssertEqual(target.creationFolderURL, target.url)
        XCTAssertEqual(target.renameRow, 3)
        XCTAssertNil(ProjectNavigatorContextMenuTarget(
            url: target.url,
            isDirectory: true,
            row: -1
        ).renameRow)
    }
}

@MainActor
final class AppKitContextMenuBuilderTests: XCTestCase {
    @objc private func invoke(_ sender: NSMenuItem) {}

    func testBuilderRendersSectionsSubmenusShortcutTooltipAndState() throws {
        let submenu = ContextMenuBlueprint(sections: [[
            ContextMenuItemSpec(
                id: .copyValue,
                titleKey: "Copy",
                symbolName: "doc.on.doc",
                toolTip: "Copy the value",
                state: { _ in .on }
            ),
        ]])
        let blueprint = ContextMenuBlueprint(sections: [
            [ContextMenuItemSpec(id: .openAs, titleKey: "Open As", submenu: submenu)],
            [ContextMenuItemSpec(
                id: .moveToTrash,
                titleKey: "Move to Trash",
                shortcut: ContextMenuShortcut("\u{7f}", modifiers: .command)
            )],
        ])
        let context = ContextMenuContext(surface: .inspector)
        let resolved = ContextMenuResolution.resolve(context: context, blueprint: blueprint)
        let url = URL(fileURLWithPath: "/tmp/value")
        let builder = AppKitContextMenuBuilder(target: self, actions: [
            .copyValue: #selector(invoke(_:)),
            .moveToTrash: #selector(invoke(_:)),
        ])

        let menu = builder.makeMenu(from: resolved, representedObject: url)

        XCTAssertFalse(menu.allowsContextMenuPlugIns)
        XCTAssertEqual(menu.items.count, 3)
        XCTAssertTrue(menu.items[1].isSeparatorItem)
        let parent = menu.items[0]
        XCTAssertTrue(parent.isEnabled)
        let childMenu = try XCTUnwrap(parent.submenu)
        XCTAssertFalse(childMenu.allowsContextMenuPlugIns)
        let child = childMenu.items[0]
        XCTAssertEqual(child.state, .on)
        XCTAssertEqual(child.toolTip, "Copy the value")
        XCTAssertNotNil(child.image)
        XCTAssertTrue(child.target === self)
        XCTAssertEqual(child.representedObject as? URL, url)

        let trash = menu.items[2]
        XCTAssertEqual(trash.keyEquivalent, "\u{7f}")
        XCTAssertEqual(trash.keyEquivalentModifierMask, .command)
        XCTAssertTrue(trash.isEnabled)
    }
}
