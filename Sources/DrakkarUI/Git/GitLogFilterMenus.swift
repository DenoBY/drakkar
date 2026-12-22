import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The rows of the Git log's filter popovers, drawn from what ``GitLogFilterMenu`` lists; a press goes back to it.
struct GitLogFilterMenus {
    let menu: GitLogFilterMenu

    /// The content of the popover of `chip`, narrowed by the popover's search `query`.
    func content(for chip: GitLogChip, query: String) -> PopoverContent {
        switch chip {
        case .project: projectContent()
        case .branch: branchContent(query)
        case .user: userContent(query)
        case .date: dateContent()
        case .paths: pathContent(query)
        }
    }

    /// The Date chip's value: the preset's name, or the range's days.
    static func dateName(_ filter: LogDateFilter) -> String {
        switch filter {
        case .last24Hours: "Last 24 hours"
        case .last7Days: "Last 7 days"
        case .last30Days: "Last 30 days"
        case .range(let from, let to):
            "\(GitFormat.day(from, withYear: false)) – \(GitFormat.day(to, withYear: false))"
        }
    }

    /// The icon of a ref in the Branch popover, as the branch menu marks it: the tag of the current branch,
    /// the starred tag when it is a favourite too, a star for a favourite, else the branch or the tag.
    static func refIcon(isTag: Bool, isCurrent: Bool, favourite: Bool) -> Icon {
        if isTag { return .gitTag }
        switch (favourite, isCurrent) {
        case (true, true): return .currentBranchFavourite
        case (true, false): return .star
        case (false, true): return .currentBranch
        case (false, false): return .branch
        }
    }

    /// The accent for the current branch and favourites, the remote purple for the others.
    static func refIconColor(isTag: Bool, isCurrent: Bool, favourite: Bool) -> RGBA {
        !isTag && (favourite || isCurrent) ? Theme.Color.accentText : Theme.Color.statusRemote
    }

    /// The Branch popover: All branches, then LOCAL, REMOTE and TAGS, or each project's branches and tags under
    /// its name in a folder of several repositories.
    private func branchContent(_ query: String) -> PopoverContent {
        let menu = menu
        var rows: [PopoverRow] = [
            .option(
                title: "All branches",
                icon: .gitList,
                iconColor: Theme.Color.textMuted,
                note: nil,
                isOn: menu.isAllBranches
            ) { menu.chooseAllBranches() }
        ]
        let groups = menu.branchChoices(query)
        let byProject = menu.isMultiRepo
        if !byProject { rows.append(.divider) }
        for group in groups {
            if byProject { rows.append(.divider) }
            rows.append(.label(group.title))
            for choice in group.choices {
                let isTag = choice.ref.kind == .tag
                let isCurrent = choice.ref.isCurrent
                rows.append(
                    .option(
                        title: choice.ref.name,
                        icon: Self.refIcon(isTag: isTag, isCurrent: isCurrent, favourite: choice.isFavourite),
                        iconColor: Self.refIconColor(isTag: isTag, isCurrent: isCurrent, favourite: choice.isFavourite),
                        note: nil,
                        isOn: choice.isOn
                    ) { menu.choose(choice) }
                )
            }
        }
        return PopoverContent(search: "Search branches", rows: rows)
    }

    /// The Project popover: a checkbox per project with its commits; none ticked shows them all.
    private func projectContent() -> PopoverContent {
        let menu = menu
        let choices = menu.projectChoices()
        var rows: [PopoverRow] = [
            .tick(
                title: "All projects",
                icon: nil,
                note: "\(menu.allProjectCommits)",
                isOn: menu.isAllProjects
            ) { menu.chooseAllProjects() },
            .divider,
        ]
        for choice in choices {
            rows.append(
                .tick(title: choice.name, icon: .folder, note: "\(choice.commits)", isOn: choice.isOn) {
                    menu.toggleProject(choice.name)
                }
            )
        }
        return PopoverContent(rows: rows)
    }

    private func userContent(_ query: String) -> PopoverContent {
        let menu = menu
        var rows: [PopoverRow] = []
        if let me = menu.meChoice(query) {
            rows.append(
                .option(title: "me", icon: .gitPerson, iconColor: Theme.Color.textMuted, note: me.name, isOn: me.isOn) {
                    menu.chooseAuthor(me.name)
                }
            )
            rows.append(.divider)
        }
        for author in menu.authorChoices(query) {
            rows.append(
                .option(
                    title: author.name,
                    icon: .gitPerson,
                    iconColor: Theme.Color.textMuted,
                    note: plural(author.commits ?? 0, "commit"),
                    isOn: author.isOn
                ) { menu.chooseAuthor(author.name) }
            )
        }
        return PopoverContent(search: "Search authors", rows: rows)
    }

    private func dateContent() -> PopoverContent {
        let menu = menu
        let current = menu.date
        var rows: [PopoverRow] = GitLogFilterMenu.datePresets.map { filter in
            .option(
                title: Self.dateName(filter),
                icon: .clock,
                iconColor: Theme.Color.textMuted,
                note: nil,
                isOn: current == filter
            ) { menu.chooseDate(filter) }
        }
        let range = menu.rangeChoice()
        rows.append(.divider)
        // `Select…` shows the From and To fields without closing the popover.
        rows.append(
            .expander(
                title: "Select…",
                icon: .calendar,
                note: range.isShown ? nil : "a range of days",
                isOn: range.isOn
            ) { menu.toggleRange() }
        )
        guard range.isShown else { return PopoverContent(rows: rows) }
        let footer = PopoverFooter.range(from: GitFormat.day(range.from), to: GitFormat.day(range.to)) { one, other in
            menu.chooseRange(one, other)
        }
        return PopoverContent(rows: rows, footer: footer)
    }

    private func pathContent(_ query: String) -> PopoverContent {
        let menu = menu
        let search = "Find a file or folder"
        guard let choices = menu.pathChoices(query) else {
            return PopoverContent(search: search, rows: [], footer: .hint("Reading files…"))
        }
        let rows: [PopoverRow] = choices.map { choice in
            .check(
                title: choice.title,
                icon: choice.isFolder ? .folder : .file,
                indent: choice.isFolder || choice.folder == nil
                    ? 0 : LogPanelMetrics.treeIndent + DesignTokens.Space.s4,
                state: choice.check,
                isOpen: choice.isOpen,
                toggle: { menu.togglePath(choice) },
                expand: { if choice.isFolder { menu.toggleFolder(choice.path) } }
            )
        }
        return PopoverContent(search: search, rows: rows, footer: .hint("Shows commits that touch any checked path"))
    }
}
