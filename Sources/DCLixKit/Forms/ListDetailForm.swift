import Foundation

/// The two-pane DECforms shape a full-screen VMS catalogue browser uses:
/// a scrolling list on the left with a reverse-video cursor bar, the
/// selected record on the right, and a live type-to-find field along the
/// bottom. Every DCLix system-management form is one of these, so they
/// all navigate identically -- arrows move, typing filters, DEL erases,
/// Ctrl/U clears, Ctrl/Z leaves.
open class ListDetailForm: DECFormsScreen {

    /// One row of the list pane and the record it opens.
    public struct Item {
        /// Left-hand key column, e.g. a username or parameter name.
        public let key: String
        /// Right-hand column of the list cell, e.g. a UIC or a status.
        public let note: String
        /// Extra text the find field also matches against.
        public let searchText: String
        /// The detail record, one line per row.
        public let detail: [String]

        public init(key: String, note: String = "", searchText: String = "", detail: [String]) {
            self.key = key
            self.note = note
            self.searchText = searchText
            self.detail = detail
        }
    }

    public let formTitle: String
    public let subtitle: String
    /// The `V1.4`-style version shown beside the title.
    public let version: String
    /// Bottom navigation hint.
    open var navigationHint: String

    /// Width of the list pane's interior.
    open var listWidth: Int = 24
    /// Visible list rows.
    open var listRows: Int = 14
    /// Width of the type-to-find field.
    open var findFieldLength: Int = 20
    /// Label in front of the find field.
    open var findLabel: String = "Find:"

    public private(set) var selection: Int = 0
    public private(set) var filter: String = ""
    private var child: DECFormsScreen?
    /// Set by a subclass when a key run produced a message to show after
    /// the form closes.
    public var closingMessage: String = ""

    public init(title: String, subtitle: String, version: String,
                navigationHint: String = DCLixStrings.t(
                    "form.nav.default",
                    "Arrows select  ·  type to find  ·  DEL erase  ·  Ctrl/Z exit",
                    "Flèches : sélection  ·  saisie : recherche  ·  SUPPR : effacer  ·  Ctrl/Z : quitter")) {
        self.formTitle = title
        self.subtitle = subtitle
        self.version = version
        self.navigationHint = navigationHint
    }

    // MARK: -- subclass hooks

    /// The full, unfiltered item list. Recomputed on every repaint so a
    /// form always shows current state.
    open func items() -> [Item] { [] }

    /// Extra rows between the list block and the find field -- a form's
    /// own status or command line.
    open func footerRows() -> [String] { [] }

    /// Handle a key the base class didn't consume. Return nil to fall
    /// through to the default handling.
    open func handleFormKey(_ key: DECFormsKey, selected: Item?) -> DECFormsOutcome? { nil }

    /// Open a child form (called by a subclass from `handleFormKey`).
    public func present(_ form: DECFormsScreen) {
        child = form
    }

    public func pendingChildForm() -> DECFormsScreen? {
        defer { child = nil }
        return child
    }

    public func exitMessage() -> String {
        defer { closingMessage = "" }
        return closingMessage
    }

    // MARK: -- filtering

    public func filteredItems() -> [Item] {
        let all = items()
        guard !filter.isEmpty else { return all }
        let needle = filter.uppercased()
        return all.filter {
            $0.key.uppercased().contains(needle)
                || $0.note.uppercased().contains(needle)
                || $0.searchText.uppercased().contains(needle)
        }
    }

    public var selectedItem: Item? {
        let list = filteredItems()
        guard list.indices.contains(selection) else { return nil }
        return list[selection]
    }

    // MARK: -- rendering

    open func render(width: Int) -> String {
        var panel = DECFormsPanel(width: width)
        let list = filteredItems()
        if selection >= list.count { selection = max(0, list.count - 1) }

        panel.top()
        panel.line(panel.centered("\(formTitle)  \(version)"), reverse: true)
        panel.line(panel.centered(subtitle))
        panel.splitRule(left: "├", join: "┬", right: "┤", listWidth: listWidth)

        let detail = list.indices.contains(selection)
            ? list[selection].detail
            : ["", "  " + t("form.nomatch", "(no records match the find field)",
                            "(aucun enregistrement ne correspond)")]

        // Scroll the list so the cursor stays roughly centred.
        var top = 0
        if list.count > listRows {
            top = min(max(0, selection - listRows / 2), list.count - listRows)
        }

        for row in 0..<listRows {
            let index = top + row
            var cell = ""
            if index < list.count {
                let marker = index == selection ? "▶" : " "
                let keyWidth = max(4, listWidth - 3 - list[index].note.count)
                cell = "\(marker)\(DECFormsPanel.clamp(list[index].key, keyWidth)) \(list[index].note)"
            }
            panel.split(list: cell,
                        detail: row < detail.count ? detail[row] : "",
                        listWidth: listWidth,
                        selected: index == selection && index < list.count)
        }

        panel.splitRule(left: "├", join: "┴", right: "┤", listWidth: listWidth)

        for row in footerRows() { panel.line(row) }

        let field = DECFormsPanel.field(filter, length: findFieldLength)
        let count = list.count == 1
            ? t("form.onerecord", "1 record", "1 enregistrement")
            : t("form.records", "\(list.count) records", "\(list.count) enregistrements")
        panel.labelled("\(findLabel) \(field)", count)
        panel.line("  " + navigationHint)
        panel.bottom()
        return panel.render()
    }

    // MARK: -- key handling

    open func handle(keys: [DECFormsKey]) -> DECFormsOutcome {
        var outcome: DECFormsOutcome = .unchanged
        for key in keys {
            let list = filteredItems()
            if let custom = handleFormKey(key, selected: selectedItem) {
                if custom == .exit || custom == .pop { return custom }
                outcome = custom
                continue
            }
            switch key {
            case .exit:
                return .pop
            case .up:
                if selection > 0 { selection -= 1; outcome = .redraw }
            case .down:
                if selection < list.count - 1 { selection += 1; outcome = .redraw }
            case .pageUp:
                if selection > 0 {
                    selection = max(0, selection - listRows)
                    outcome = .redraw
                }
            case .pageDown:
                if selection < list.count - 1 {
                    selection = min(list.count - 1, selection + listRows)
                    outcome = .redraw
                }
            case .home:
                if selection != 0 { selection = 0; outcome = .redraw }
            case .end:
                if selection != list.count - 1 {
                    selection = max(0, list.count - 1); outcome = .redraw
                }
            case .backspace:
                if !filter.isEmpty {
                    filter.removeLast(); selection = 0; outcome = .redraw
                }
            case .clearField:
                if !filter.isEmpty { filter = ""; selection = 0; outcome = .redraw }
            case .character(let character):
                if filter.count < findFieldLength {
                    filter.append(Character(character.uppercased()))
                    selection = 0
                    outcome = .redraw
                }
            default:
                break
            }
        }
        return outcome
    }

    /// Reset the cursor -- used when a subclass changes the underlying data.
    public func resetSelection() { selection = 0 }
    public func clearFilter() { filter = ""; selection = 0 }
}
