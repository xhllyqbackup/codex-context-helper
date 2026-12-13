import AppKit
import Foundation

struct EditorDraft {
    var windowDefault: Bool
    var compactDefault: Bool
    var windowText: String
    var compactText: String
    var linked: Bool
    var ratioText: String
    var kilos: Bool
    var error: String? = nil
}

final class AppController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    var manager = ModelManager()
    var configURL: URL
    var cacheURL: URL?
    let preferencesURL: URL
    var backupRoot: URL
    var latestBackup: URL?
    var drafts: [String: EditorDraft] = [:]
    var selectedID: String?
    var loaded = false
    var rendering = false
    var loading = false
    var loadGeneration = 0
    var catalogPending = false
    var saveConditionsValid = false
    var visibleModels: [ModelChoice] = []
    var window: NSWindow!
    let table = NSTableView()
    let search = NSTextField()
    let filter = NSPopUpButton()
    let showHidden = NSButton(checkboxWithTitle: L.text("显示隐藏模型", "Show hidden models"), target: nil, action: nil)
    let configLabel = NSTextField(wrappingLabelWithString: "")
    let sourceLabel = NSTextField(wrappingLabelWithString: "")
    let statusLabel = NSTextField(wrappingLabelWithString: L.text("正在读取本地资料…", "Reading local data…"))
    let modelTitle = NSTextField(labelWithString: L.text("请选择模型", "Select a model"))
    let defaultWindow = NSButton(checkboxWithTitle: L.text("上下文使用模型默认", "Use default context"), target: nil, action: nil)
    let defaultCompact = NSButton(checkboxWithTitle: L.text("自动压缩使用模型默认", "Use default compact threshold"), target: nil, action: nil)
    let unit = NSPopUpButton()
    let windowInput = NSTextField()
    let compactInput = NSTextField()
    let linked = NSButton(checkboxWithTitle: L.text("按比例联动", "Link by ratio"), target: nil, action: nil)
    let ratio = NSTextField()
    let maximumLabel = NSTextField(wrappingLabelWithString: L.text("Codex 可配置上限：未知", "Codex configurable limit: Unknown"))
    let defaultLabel = NSTextField(wrappingLabelWithString: L.text("模型默认：未知", "Model defaults: Unknown"))
    let valueLabel = NSTextField(wrappingLabelWithString: "")
    let errorLabel = NSTextField(wrappingLabelWithString: "")
    let scope = NSPopUpButton()
    let switchModel = NSButton(checkboxWithTitle: L.text("同时将右侧模型设为 Codex 默认模型", "Set selected model as Codex default"), target: nil, action: nil)
    let saveButton = NSButton(title: L.text("保存设置", "Save Settings"), target: nil, action: nil)
    let backupLabel = NSTextField(wrappingLabelWithString: "")
    let logView = NSTextView()
    let manualInput = NSTextField()
    let languagePicker = NSPopUpButton()
    var onLanguageChange: (() -> Void)?
    @objc func changeLanguage() {
        let english = languagePicker.indexOfSelectedItem == 1
        guard english != L.english else { return }
        guard !hasPending || ask(L.text("切换语言？", "Switch language?"), details: L.text("尚未保存的修改和输入草稿将被丢弃。", "Unsaved edits and drafts will be discarded."), accept: L.text("切换", "Switch")) else {
            languagePicker.selectItem(at: L.english ? 1 : 0); return
        }
        do {
            try L.save(english, preferences: preferencesURL)
            onLanguageChange?()
        } catch {
            languagePicker.selectItem(at: L.english ? 1 : 0)
            showError(error)
        }
    }

    init(config: URL, cache: URL? = nil, preferences: URL? = nil) {
        configURL = config
        cacheURL = cache
        preferencesURL = preferences ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/CodexContextHelper/preferences.json")
        backupRoot = preferencesURL.deletingLastPathComponent().appendingPathComponent("Backups")
        super.init()
        if let data = try? Data(contentsOf: preferencesURL), let preferences = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            if let path = preferences["backup_root"] { backupRoot = URL(fileURLWithPath: path) }
            if let path = preferences["latest_backup"] { latestBackup = URL(fileURLWithPath: path) }
        }
    }

    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 850), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = L.text("Codex 上下文调整助手 · Mac", "Codex Context Helper · Mac")
        window.minSize = NSSize(width: 1080, height: 780)
        window.delegate = self
        window.isReleasedWhenClosed = false
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 8
        root.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 18, right: 20)
        root.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        window.contentView = content
        content.addSubview(root)
        NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo: content.leadingAnchor), root.trailingAnchor.constraint(equalTo: content.trailingAnchor), root.topAnchor.constraint(equalTo: content.topAnchor), root.bottomAnchor.constraint(equalTo: content.bottomAnchor)])

        let title = NSTextField(labelWithString: L.text("模型与上下文设置", "Model & context settings"))
        title.font = .systemFont(ofSize: 25, weight: .semibold)
        languagePicker.addItems(withTitles: ["简体中文", "English"])
        languagePicker.selectItem(at: L.english ? 1 : 0)
        languagePicker.target = self
        languagePicker.action = #selector(changeLanguage)
        languagePicker.setAccessibilityIdentifier("language-picker")
        let headingRow = row([title, spacer(), languagePicker])
        root.addArrangedSubview(headingRow)
        configLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        configLabel.isSelectable = true
        let paths = row([configLabel, button(L.text("选择配置…", "Select config…"), #selector(chooseConfig)), button(L.text("重新读取", "Reload"), #selector(reloadClicked)), button(L.text("环境详情", "Environment"), #selector(showEnvironment))])
        configLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        root.addArrangedSubview(paths)
        statusLabel.font = .systemFont(ofSize: 12)
        root.addArrangedSubview(statusLabel)

        let body = NSStackView()
        body.orientation = .horizontal
        body.alignment = .top
        body.spacing = 20
        let left = makeModelList()
        let right = makeEditor()
        body.addArrangedSubview(left)
        body.addArrangedSubview(right)
        left.widthAnchor.constraint(equalToConstant: 600).isActive = true
        right.widthAnchor.constraint(equalTo: body.widthAnchor, constant: -620).isActive = true
        right.setContentHuggingPriority(.defaultLow, for: .horizontal)
        root.addArrangedSubview(body)
        body.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -40).isActive = true
        body.setContentHuggingPriority(.defaultLow, for: .vertical)
        body.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        left.heightAnchor.constraint(equalTo: body.heightAnchor).isActive = true
        right.heightAnchor.constraint(equalTo: body.heightAnchor).isActive = true
        root.addArrangedSubview(NSBox.separator())

        saveButton.target = self
        saveButton.action = #selector(saveClicked)
        saveButton.bezelStyle = .rounded
        saveButton.bezelColor = .systemBlue
        saveButton.font = .systemFont(ofSize: 17, weight: .semibold)
        saveButton.controlSize = .large
        saveButton.widthAnchor.constraint(equalToConstant: 150).isActive = true
        saveButton.heightAnchor.constraint(equalToConstant: 42).isActive = true
        saveButton.setAccessibilityIdentifier("save-settings")
        switchModel.target = self
        switchModel.action = #selector(switchChanged)
        root.addArrangedSubview(row([saveButton, switchModel, spacer()]))
        let notice = NSTextField(wrappingLabelWithString: L.text("保存后会自动备份并核对。配置在新进程启动时读取；请在空闲时重新打开 Codex。当前聊天是否采用，需要另行验证。", "Saving automatically backs up and verifies files. Restart Codex when idle to load the configuration. Verify actual chat usage separately."))
        notice.font = .systemFont(ofSize: 11)
        notice.textColor = .secondaryLabelColor
        root.addArrangedSubview(notice)
        backupLabel.font = .systemFont(ofSize: 11)
        backupLabel.isSelectable = true
        root.addArrangedSubview(backupLabel)
        root.addArrangedSubview(row([button(L.text("配置文件", "Open config"), #selector(openConfig)), button(L.text("配置目录", "Config folder"), #selector(openConfigFolder)), button(L.text("备份目录", "Backups"), #selector(openBackups)), button(L.text("最近备份", "Latest backup"), #selector(revealBackup)), button(L.text("设置备份位置…", "Backup location…"), #selector(chooseBackup)), button(L.text("从备份恢复…", "Restore backup…"), #selector(restoreBackup)), spacer()]))
        let logScroll = NSScrollView()
        logScroll.hasVerticalScroller = true
        logScroll.borderType = .bezelBorder
        logView.isEditable = false
        logView.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        logView.textContainerInset = NSSize(width: 8, height: 7)
        logScroll.documentView = logView
        root.addArrangedSubview(logScroll)
        logScroll.heightAnchor.constraint(equalToConstant: 58).isActive = true
        for view in root.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -40).isActive = true
        }
        updatePaths()
        window.center()
    }

    private func makeModelList() -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 9
        let heading = NSTextField(labelWithString: L.text("模型列表", "Models"))
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        box.addArrangedSubview(heading)
        search.placeholderString = L.text("搜索模型名称或标识", "Search name or ID")
        search.delegate = self
        search.setAccessibilityIdentifier("model-search")
        box.addArrangedSubview(search)
        filter.addItems(withTitles: [L.text("全部状态", "All statuses"), L.text("已选择", "Checked"), L.text("已修改", "Modified"), L.text("待保存", "Unsaved")])
        filter.target = self
        filter.action = #selector(filterChanged)
        showHidden.target = self
        showHidden.action = #selector(filterChanged)
        box.addArrangedSubview(row([filter, showHidden, spacer()]))
        table.columnAutoresizingStyle = .noColumnAutoresizing
        for (id, title, width) in [("check", L.text("选择", "Pick"), 44.0), ("name", L.text("模型", "Model"), 145.0), ("context", L.text("容量 / K", "Context / K"), 72.0), ("compact", L.text("压缩 / K", "Compact / K"), 78.0), ("limit", L.text("Codex 上限 / K", "Codex limit / K"), 105.0), ("status", L.text("状态", "Status"), 90.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.minWidth = width
            table.addTableColumn(column)
        }
        table.delegate = self
        table.dataSource = self
        table.rowHeight = 44
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.setAccessibilityIdentifier("models-table")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = table
        box.addArrangedSubview(scroll)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        box.addArrangedSubview(row([button(L.text("全选显示项", "Check visible"), #selector(checkVisible)), button(L.text("清空勾选", "Clear checked"), #selector(clearChecks)), spacer()]))
        manualInput.placeholderString = L.text("手动添加准确模型标识", "Enter exact model ID")
        box.addArrangedSubview(row([manualInput, button(L.text("添加", "Add"), #selector(addManualClicked))]))
        box.addArrangedSubview(row([button(L.text("更新模型信息", "Refresh models"), #selector(refreshCatalog)), button(L.text("导入官方目录…", "Import catalog…"), #selector(importCatalog)), spacer()]))
        sourceLabel.font = .systemFont(ofSize: 10)
        sourceLabel.textColor = .secondaryLabelColor
        sourceLabel.isSelectable = true
        box.addArrangedSubview(sourceLabel)
        for view in box.arrangedSubviews { view.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true }
        return box
    }

    private func makeEditor() -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 7
        modelTitle.font = .systemFont(ofSize: 17, weight: .semibold)
        modelTitle.isSelectable = true
        box.addArrangedSubview(modelTitle)
        maximumLabel.font = .systemFont(ofSize: 13, weight: .medium)
        box.addArrangedSubview(maximumLabel)
        defaultLabel.font = .systemFont(ofSize: 11)
        defaultLabel.textColor = .secondaryLabelColor
        box.addArrangedSubview(defaultLabel)
        unit.addItems(withTitles: [L.text("K token（1K = 1000）", "K token (1K = 1000)"), "token"])
        unit.target = self
        unit.action = #selector(unitChanged)
        box.addArrangedSubview(row([NSTextField(labelWithString: L.text("输入单位", "Unit")), unit, spacer()]))
        for control in [defaultWindow, defaultCompact, linked] {
            control.target = self
            control.action = #selector(editorChanged)
        }
        for field in [windowInput, compactInput, ratio] { field.delegate = self }
        windowInput.setAccessibilityIdentifier("context-window")
        compactInput.setAccessibilityIdentifier("compact-threshold")
        ratio.widthAnchor.constraint(equalToConstant: 65).isActive = true
        box.addArrangedSubview(defaultWindow)
        box.addArrangedSubview(labeledField(L.text("上下文容量", "Context size"), windowInput))
        box.addArrangedSubview(defaultCompact)
        box.addArrangedSubview(labeledField(L.text("自动压缩阈值", "Compact threshold"), compactInput))
        box.addArrangedSubview(row([linked, ratio, NSTextField(labelWithString: L.text("%（1–90）", "% (1–90)")), spacer()]))
        valueLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        box.addArrangedSubview(valueLabel)
        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.textColor = .systemRed
        box.addArrangedSubview(errorLabel)
        box.addArrangedSubview(NSBox.separator())
        scope.addItems(withTitles: [L.text("当前模型", "Current model"), L.text("勾选模型", "Checked models"), L.text("全部支持配置的模型（含隐藏项）", "All configurable models (incl. hidden)")])
        box.addArrangedSubview(row([NSTextField(labelWithString: L.text("操作对象", "Apply to")), scope, spacer()]))
        let apply = button(L.text("修改参数到所选模型", "Apply to selected models"), #selector(applyBatch))
        apply.font = .systemFont(ofSize: 14, weight: .medium)
        box.addArrangedSubview(apply)
        let restore = button(L.text("恢复所选默认", "Reset selected"), #selector(restoreSelected))
        let restoreAll = button(L.text("全部恢复默认", "Reset all"), #selector(restoreAllClicked))
        restore.bezelColor = .systemOrange
        restoreAll.bezelColor = .systemOrange
        box.addArrangedSubview(row([restore, restoreAll, spacer()]))
        let hint = NSTextField(wrappingLabelWithString: L.text("批量修改和恢复默认会先更新列表。确认参数后，点击蓝色“保存设置”写入。隐藏模型也属于“全部”范围。", "Batch edits and resets are staged. Click Save Settings to apply. All includes hidden models."))
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        box.addArrangedSubview(hint)
        let flexible = spacer()
        box.addArrangedSubview(flexible)
        flexible.setContentHuggingPriority(.defaultLow, for: .vertical)
        for view in box.arrangedSubviews { view.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true }
        return box
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        return stack
    }
    private func labeledField(_ title: String, _ field: NSTextField) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: L.english ? 145 : 102).isActive = true
        return row([label, field])
    }
    private func spacer() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return view
    }
    private func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }
    private var selected: ModelChoice? { manager.models.first { $0.id == selectedID } }
    var hasPending: Bool { catalogPending || manager.models.contains { $0.dirty } || drafts.values.contains { $0.error != nil } || switchModel.state == .on }

    func loadSynchronously() throws {
        let next = ModelManager()
        try next.load(configPath: configURL, cacheOverride: cacheURL)
        manager = next
        loaded = true
        drafts.removeAll()
        selectedID = manager.models.first(where: { $0.id == manager.activeModel })?.id ?? manager.models.first?.id
        finishLoad()
    }

    func loadAsync() {
        loadGeneration += 1
        let generation = loadGeneration
        loading = true
        loaded = false
        saveButton.isEnabled = false
        statusLabel.stringValue = L.text("正在读取配置、模型目录和文件条件…", "Reading config, model catalog and file conditions…")
        let config = configURL, cache = cacheURL
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let next = ModelManager()
            let result: Result<ModelManager, Error>
            do { try next.load(configPath: config, cacheOverride: cache); result = .success(next) }
            catch { result = .failure(error) }
            DispatchQueue.main.async {
                guard let self = self, self.loadGeneration == generation,
                      self.configURL == config, self.cacheURL == cache else { return }
                self.loading = false
                switch result {
                case .success(let next):
                    self.manager = next
                    self.loaded = true
                    self.drafts.removeAll()
                    self.selectedID = next.models.first(where: { $0.id == next.activeModel })?.id ?? next.models.first?.id
                    self.finishLoad()
                case .failure(let error):
                    self.loaded = false
                    self.manager = ModelManager()
                    self.selectedID = nil
                    self.statusLabel.stringValue = L.text("读取未完成：\(error.localizedDescription)  请选择配置或修复资料后重新读取。", "Load incomplete: \(L.detail(error.localizedDescription))  Select a config or fix the issue and reload.")
                    self.appendLog(self.statusLabel.stringValue)
                    self.refreshList()
                    self.renderEditor()
                }
                self.updatePaths()
            }
        }
    }

    private func finishLoad() {
        catalogPending = false
        switchModel.state = .off
        sourceLabel.stringValue = L.text("来源：", "Source: ") + L.detail(manager.sourceDescription)
        let writable = updateSaveConditions()
        statusLabel.stringValue = L.text("已读取 \(manager.models.count) 个模型 · 当前默认：\(manager.activeModel.isEmpty ? "未指定" : manager.activeModel) · \(writable ? "保存权限将在写入时核验" : "配置可能只读，请检查文件权限")", "Loaded \(manager.models.count) models · Default: \(manager.activeModel.isEmpty ? "Not set" : manager.activeModel) · \(writable ? "Write access verified on save" : "Config may be read-only; check permissions")")
        appendLog(L.text("已读取配置与完整官方目录。检测只读；目录可见不代表账号可用。", "Loaded config and full official catalog. Read-only check; visibility does not establish account access."))
        refreshList()
        renderEditor()
        updatePaths()
    }

    func refreshList() {
        let query = search.stringValue.lowercased().trimmingCharacters(in: .whitespaces)
        visibleModels = manager.models.filter { m in
            if showHidden.state != .on && m.visibility == "hide" { return false }
            if !query.isEmpty && !(m.id.lowercased().contains(query) || m.name.lowercased().contains(query)) { return false }
            switch filter.indexOfSelectedItem {
            case 1: return m.checked
            case 2: return m.modified
            case 3: return m.dirty || drafts[m.id]?.error != nil
            default: return true
            }
        }
        rendering = true
        table.reloadData()
        if let id = selectedID, let index = visibleModels.firstIndex(where: { $0.id == id }) { table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
        else { table.deselectAll(nil) }
        rendering = false
        saveButton.isEnabled = loaded && !loading && saveConditionsValid
    }

    func numberOfRows(in tableView: NSTableView) -> Int { visibleModels.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < visibleModels.count else { return nil }
        let model = visibleModels[row]
        switch tableColumn?.identifier.rawValue {
        case "check":
            let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(checkedChanged(_:)))
            check.state = model.checked ? .on : .off
            check.tag = row
            check.setAccessibilityLabel(L.text("选择 ", "Pick ") + model.id)
            return check
        case "name":
            let text = NSTextField(wrappingLabelWithString: model.name + (model.name == model.id ? "" : "\n" + model.id))
            text.font = .systemFont(ofSize: 11)
            text.toolTip = model.id
            return text
        case "limit":
            let text = NSTextField(labelWithString: model.maxWindow.map { ModelManager.input($0, kilos: true) + "K" } ?? L.text("未知", "Unknown"))
            text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            return text
        case "context", "compact":
            let value = tableColumn?.identifier.rawValue == "context" ? model.window : model.compact
            let text = NSTextField(labelWithString: value.map { ModelManager.input($0, kilos: true) } ?? L.text("未知", "Unknown"))
            text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            text.toolTip = L.format(value)
            return text
        default:
            let state = drafts[model.id]?.error != nil ? L.text("输入待修正", "Invalid input") : model.dirty ? L.text("待保存", "Unsaved") : model.modified ? L.text("已自定义", "Customized") : L.text("使用默认", "Default")
            let text = NSTextField(labelWithString: state)
            text.font = .systemFont(ofSize: 11)
            text.textColor = drafts[model.id]?.error != nil ? .systemRed : model.dirty ? .systemBlue : .secondaryLabelColor
            return text
        }
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !rendering, table.selectedRow >= 0, table.selectedRow < visibleModels.count else { return }
        selectedID = visibleModels[table.selectedRow].id
        renderEditor()
    }

    private func initialDraft(_ model: ModelChoice) -> EditorDraft {
        EditorDraft(windowDefault: model.customWindow == nil, compactDefault: model.customCompact == nil, windowText: ModelManager.input(model.window, kilos: true), compactText: ModelManager.input(model.compact, kilos: true), linked: model.linked, ratioText: NSDecimalNumber(decimal: model.ratio).stringValue, kilos: true)
    }

    func renderEditor() {
        rendering = true
        defer { rendering = false }
        guard let model = selected else {
            modelTitle.stringValue = L.text("请选择模型", "Select a model")
            for control in [defaultWindow, defaultCompact, linked] { control.isEnabled = false }
            for field in [windowInput, compactInput, ratio] { field.isEnabled = false; field.stringValue = "" }
            return
        }
        let draft = drafts[model.id] ?? initialDraft(model)
        modelTitle.stringValue = model.name + (model.catalogSupported ? "" : L.text("（手动标识）", " (manual ID)"))
        maximumLabel.stringValue = L.text("Codex 可配置上限：", "Codex configurable limit: ") + L.format(model.maxWindow)
        defaultLabel.stringValue = L.text("默认容量：", "Default context: ") + L.format(model.defaultWindow) + L.text("\n默认压缩阈值：", "\nDefault compact: ") + L.format(model.defaultCompact)
        defaultWindow.isEnabled = true
        defaultCompact.isEnabled = true
        defaultWindow.state = draft.windowDefault ? .on : .off
        defaultCompact.state = draft.compactDefault ? .on : .off
        unit.selectItem(at: draft.kilos ? 0 : 1)
        windowInput.stringValue = draft.windowDefault ? ModelManager.input(model.window, kilos: draft.kilos) : draft.windowText
        compactInput.stringValue = draft.compactDefault ? ModelManager.input(model.compact, kilos: draft.kilos) : draft.compactText
        windowInput.isEnabled = !draft.windowDefault
        compactInput.isEnabled = !draft.compactDefault && !draft.linked
        linked.state = draft.linked ? .on : .off
        linked.isEnabled = !draft.compactDefault
        ratio.stringValue = draft.ratioText
        ratio.isEnabled = !draft.compactDefault && draft.linked
        errorLabel.stringValue = L.detail(draft.error ?? "")
        updateValueLabel(model)
    }

    private func updateValueLabel(_ model: ModelChoice) {
        let effective = model.window.map { $0 * Int64(model.effectivePercent) / 100 }
        valueLabel.stringValue = L.text("容量：\(L.format(model.window))\n压缩：\(L.format(model.compact))\n有效预算（\(model.effectivePercent)%）：\(L.format(effective))", "Context: \(L.format(model.window))\nCompact: \(L.format(model.compact))\nEffective budget (\(model.effectivePercent)%): \(L.format(effective))")
    }

    func captureEditor() {
        guard !rendering, let model = selected else { return }
        var draft = EditorDraft(windowDefault: defaultWindow.state == .on, compactDefault: defaultCompact.state == .on, windowText: windowInput.stringValue, compactText: compactInput.stringValue, linked: linked.state == .on, ratioText: ratio.stringValue, kilos: unit.indexOfSelectedItem == 0)
        do {
            let capacity = draft.windowDefault ? nil : try ModelManager.parseTokens(draft.windowText, kilos: draft.kilos)
            let resolvedWindow = capacity ?? model.defaultWindow
            let ratioText = draft.ratioText.trimmingCharacters(in: .whitespacesAndNewlines)
            let completeRatio = ratioText.range(of: "^[0-9]+(?:\\.[0-9]+)?$", options: .regularExpression) != nil
            let parsedRatio = completeRatio ? Decimal(string: ratioText, locale: Locale(identifier: "en_US_POSIX")) : nil
            if !draft.compactDefault && draft.linked && (parsedRatio == nil || parsedRatio! < 1 || parsedRatio! > 90) { throw UIError.message(L.text("联动比例须在 1%–90% 之间。", "Ratio must be between 1% and 90%.")) }
            var threshold: Int64?
            if !draft.compactDefault {
                if draft.linked {
                    guard let value = resolvedWindow, let r = parsedRatio else { throw UIError.message(L.text("模型默认容量未知，请先填写容量或关闭联动。", "Default context unknown; enter context or turn off linking.")) }
                    threshold = NSDecimalNumber(decimal: Decimal(value) * r / 100).int64Value
                    draft.compactText = ModelManager.input(threshold, kilos: draft.kilos)
                } else { threshold = try ModelManager.parseTokens(draft.compactText, kilos: draft.kilos) }
            }
            let oldW = model.customWindow, oldC = model.customCompact, oldLinked = model.linked, oldRatio = model.ratio
            model.customWindow = capacity
            model.customCompact = threshold
            model.linked = draft.linked
            if let r = parsedRatio, r >= 1, r <= 90 { model.ratio = r }
            do { try manager.validate(model) }
            catch { model.customWindow = oldW; model.customCompact = oldC; model.linked = oldLinked; model.ratio = oldRatio; throw error }
        } catch { draft.error = L.detail(error.localizedDescription) }
        drafts[model.id] = draft
        rendering = true
        compactInput.isEnabled = !draft.compactDefault && !draft.linked
        windowInput.isEnabled = !draft.windowDefault
        linked.isEnabled = !draft.compactDefault
        ratio.isEnabled = !draft.compactDefault && draft.linked
        if draft.error == nil && draft.linked && !draft.compactDefault { compactInput.stringValue = draft.compactText }
        if draft.error == nil && draft.compactDefault { compactInput.stringValue = ModelManager.input(model.compact, kilos: draft.kilos) }
        errorLabel.stringValue = L.detail(draft.error ?? "")
        updateValueLabel(model)
        rendering = false
        refreshList()
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === search { refreshList() }
        else { captureEditor() }
    }
    @objc func editorChanged() { captureEditor(); renderEditor() }
    @objc func switchChanged() { refreshList() }
    @objc func filterChanged() { refreshList() }
    @objc func checkedChanged(_ sender: NSButton) {
        guard sender.tag < visibleModels.count else { return }
        visibleModels[sender.tag].checked = sender.state == .on
        refreshList()
    }
    @objc func checkVisible() { visibleModels.forEach { $0.checked = true }; refreshList() }
    @objc func clearChecks() { manager.models.forEach { $0.checked = false }; refreshList() }

    @objc func unitChanged() {
        guard let model = selected else { return }
        let old = drafts[model.id] ?? initialDraft(model)
        let nextKilos = unit.indexOfSelectedItem == 0
        do {
            var next = old
            if !old.windowDefault { next.windowText = ModelManager.input(try ModelManager.parseTokens(old.windowText, kilos: old.kilos), kilos: nextKilos) }
            if !old.compactDefault { next.compactText = ModelManager.input(try ModelManager.parseTokens(old.compactText, kilos: old.kilos), kilos: nextKilos) }
            next.kilos = nextKilos
            drafts[model.id] = next
        } catch { appendLog(L.text("输入尚未完成，单位保持原值：", "Input incomplete; unit unchanged: ") + L.detail(error.localizedDescription)) }
        renderEditor()
    }

    func targets() -> [ModelChoice] {
        switch scope.indexOfSelectedItem {
        case 1: return manager.models.filter { $0.checked }
        case 2: return manager.models.filter { $0.catalogSupported }
        default: return selected.map { [$0] } ?? []
        }
    }

    func applyParameters() throws {
        captureEditor()
        guard let model = selected, let draft = drafts[model.id], draft.error == nil else { throw UIError.message(L.text("请先修正当前模型输入。", "Correct the current model input first.")) }
        let targets = targets()
        guard !targets.isEmpty else { throw UIError.message(L.text("请勾选要修改的模型。", "Check the models to edit.")) }
        let original = targets.map { ($0, $0.customWindow, $0.customCompact, $0.linked, $0.ratio) }
        do {
            for target in targets {
                target.customWindow = draft.windowDefault ? nil : model.customWindow
                target.customCompact = draft.compactDefault ? nil : draft.linked ? (target.window.map { NSDecimalNumber(decimal: Decimal($0) * model.ratio / 100).int64Value }) : model.customCompact
                if !draft.compactDefault && draft.linked && target.customCompact == nil { throw UIError.message(target.id + L.text(" 的默认容量未知，无法联动。", " has no known default context; cannot link.")) }
                target.linked = draft.linked
                target.ratio = model.ratio
                try manager.validate(target)
                if !target.catalogSupported && scope.indexOfSelectedItem != 0 { throw UIError.message(L.text("手动未知模型只能单独设置，不能加入批量官方目录。", "Unknown manual models can only be configured individually.")) }
            }
        } catch {
            for (target, w, c, l, r) in original { target.customWindow = w; target.customCompact = c; target.linked = l; target.ratio = r }
            throw error
        }
        for target in targets { drafts.removeValue(forKey: target.id) }
        appendLog(L.text("已修改 \(targets.count) 个模型的列表参数，尚未保存。", "Staged edits for \(targets.count) models; not saved."))
        refreshList(); renderEditor()
    }
    @objc func applyBatch() { do { try applyParameters() } catch { showError(error) } }
    @objc func restoreSelected() {
        let targets = targets()
        targets.forEach { $0.restoreDefaults(); drafts.removeValue(forKey: $0.id) }
        appendLog(L.text("已将 \(targets.count) 个模型改回默认，尚未保存。", "Reset \(targets.count) models; not saved."))
        refreshList(); renderEditor()
    }
    @objc func restoreAllClicked() {
        manager.restoreAllDefaults()
        drafts.removeAll()
        appendLog(L.text("已将助手管理的全部模型参数改回默认，尚未保存。", "Reset all managed models; not saved."))
        refreshList(); renderEditor()
    }

    func saveSettings(confirm: Bool = true) throws -> SaveResult? {
        guard loaded else { throw UIError.message(L.text("请先成功读取配置和模型目录。", "Load the config and model catalog first.")) }
        guard saveConditionsValid else { throw UIError.message(L.text("配置文件或所在目录不可写，请检查权限后重新读取。", "Config or its folder is not writable; check permissions and reload.")) }
        window.makeFirstResponder(nil)
        if let invalid = drafts.first(where: { $0.value.error != nil }) { throw UIError.message(invalid.key + "：" + (invalid.value.error ?? L.text("输入待修正", "Invalid input"))) }
        let plan = try manager.plan(switchModel: switchModel.state == .on, selected: selected)
        guard !plan.isEmpty else { appendLog(L.text("没有需要保存的改动。", "No changes to save.")) ; return nil }
        if confirm {
            let changed = manager.models.filter { $0.dirty }.map { L.text("\($0.id)：\(L.format($0.window))；压缩 \(L.format($0.compact))", "\($0.id): \(L.format($0.window)); Compact \(L.format($0.compact))") }
            let switching = switchModel.state == .on ? [L.text("默认模型 → ", "Default model → ") + (selected?.id ?? "")] : []
            let files = plan.map { $0.path.path }
            guard ask(L.text("保存以下设置？", "Save these settings?"), details: (changed + switching + [L.text("涉及文件：", "Affected files:")] + files + [L.text("备份：", "Backup: ") + backupRoot.path]).joined(separator: "\n"), accept: L.text("保存设置", "Save Settings")) else { return nil }
        }
        let result = try manager.save(backupRoot: backupRoot, switchModel: switchModel.state == .on, selected: selected)
        latestBackup = result.backupDirectory
        appendLog(L.text("已保存并核对 \(result.changedFiles) 个文件。备份：\(result.backupDirectory.path)", "Saved and verified \(result.changedFiles) files. Backup: \(result.backupDirectory.path)"))
        do { try savePreferences() } catch { appendLog(L.text("配置已保存，但偏好未保存：", "Config saved, but preferences not saved: ") + L.detail(error.localizedDescription)) }
        try loadSynchronously()
        return result
    }
    @objc func saveClicked() { do { _ = try saveSettings() } catch { showError(error) } }

    @objc func reloadClicked() {
        guard !hasPending || ask(L.text("重新读取本地资料？", "Reload local data?"), details: L.text("尚未保存的修改和输入草稿将被丢弃。", "Unsaved edits and drafts will be discarded."), accept: L.text("重新读取", "Reload")) else { return }
        loadAsync()
    }
    @objc func chooseConfig() {
        guard !hasPending || ask(L.text("切换配置文件？", "Switch config file?"), details: L.text("尚未保存的修改和输入草稿将被丢弃。", "Unsaved edits and drafts will be discarded."), accept: L.text("选择其他配置", "Choose another config")) else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowedContentTypes = []
        panel.message = L.text("选择 Codex config.toml 或官方 profile 配置文件。", "Select Codex config.toml or an official profile config file.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selectConfiguration(url)
        loadAsync()
    }
    func selectConfiguration(_ url: URL) {
        configURL = url
        cacheURL = nil
        loaded = false
        saveButton.isEnabled = false
        drafts.removeAll()
        updatePaths()
    }
    @objc func addManualClicked() {
        guard loaded else { return }
        do {
            let model = try manager.addManual(id: manualInput.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
            selectedID = model.id
            manualInput.stringValue = ""
            search.stringValue = ""
            filter.selectItem(at: 0)
            refreshList(); renderEditor()
        } catch { showError(error) }
    }
    @objc func importCatalog() {
        let panel = NSOpenPanel()
        panel.message = L.text("导入完整官方 models JSON 或 models_cache.json，保留当前自定义参数。", "Import the full official models JSON or models_cache.json, preserving custom values.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if loaded {
                try manager.refreshDefaults(path: url)
                cacheURL = url
                catalogPending = true
                sourceLabel.stringValue = L.text("来源：", "Source: ") + L.detail(manager.sourceDescription)
                // Preserve invalid drafts, but refresh default displays from the new catalog.
                appendLog(L.text("已刷新官方默认目录，尚未保存。客户端新能力需点击“保存设置”更新目录。", "Refreshed official defaults; not saved. Click Save Settings to update the catalog."))
                refreshList(); renderEditor()
            } else { cacheURL = url; loadAsync() }
        } catch { showError(error) }
    }
    @objc func refreshCatalog() {
        guard loaded else { loadAsync(); return }
        do {
            try manager.refreshDefaults(path: cacheURL ?? configURL.deletingLastPathComponent().appendingPathComponent("models_cache.json"))
            catalogPending = true
            sourceLabel.stringValue = L.text("来源：", "Source: ") + L.detail(manager.sourceDescription)
            appendLog(L.text("已更新本机官方模型信息并保留自定义参数，尚未保存。", "Refreshed local official model data; custom values retained, not saved."))
            refreshList(); renderEditor()
        } catch { showError(error) }
    }
    @objc func chooseBackup() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = L.text("选择自动备份目录。不会把备份写入 .app 或只读 DMG。", "Select a backup folder. Backups are not written into the .app or read-only DMG.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let previous = backupRoot
        backupRoot = url
        do { try savePreferences(); updatePaths(); _ = updateSaveConditions(); refreshList() }
        catch { backupRoot = previous; showError(error) }
    }
    @objc func restoreBackup() {
        guard loaded else { return }
        guard !hasPending || ask(L.text("从备份恢复？", "Restore from backup?"), details: L.text("尚未保存的输入草稿会在恢复成功后丢弃。", "Unsaved drafts will be discarded after a successful restore."), accept: L.text("选择备份", "Select backup")) else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = backupRoot
        panel.message = L.text("选择含 manifest.json 的单次备份目录。恢复前会再备份当前文件。", "Select a backup folder containing manifest.json. Current files are backed up before restore.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let approved = Set([configURL.path, manager.managedPath.path, manager.defaultsPath.path, manager.statePath.path])
            guard let manifestData = try ConfigEngine.snapshot(url.appendingPathComponent("manifest.json")),
                  let manifest = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
                  let entries = manifest["entries"] as? [[String: Any]],
                  entries.allSatisfy({ entry in (entry["path"] as? String).map { approved.contains($0) } ?? false }) else {
                throw UIError.message(L.text("备份包含助手管理范围以外的文件或格式无效，已拒绝恢复。", "Backup contains unmanaged files or invalid data; restore rejected."))
            }
            let plan = try ConfigEngine.planRestore(backupDirectory: url, allowedRoot: configURL.deletingLastPathComponent())
            guard plan.allSatisfy({ approved.contains($0.path.path) }) else {
                throw UIError.message(L.text("备份包含助手管理范围以外的文件，已拒绝恢复。请选此配置的上下文助手备份。", "Backup contains unmanaged files; restore rejected. Select this config's helper backup."))
            }
            guard ask(L.text("恢复这些文件？", "Restore these files?"), details: plan.map { $0.path.path }.joined(separator: "\n") + L.text("\n将先备份当前状态。", "\nCurrent state will be backed up first."), accept: L.text("恢复备份", "Restore backup")) else { return }
            let result = try ConfigEngine.saveBatch(plan, backupRoot: backupRoot)
            latestBackup = result.backupDirectory
            try savePreferences()
            appendLog(L.text("备份已核对并恢复；恢复前备份：", "Backup verified and restored; pre-restore backup: ") + result.backupDirectory.path)
            loadAsync()
        } catch { showError(error) }
    }
    @objc func openConfig() { NSWorkspace.shared.open(configURL) }
    @objc func openConfigFolder() { NSWorkspace.shared.open(configURL.deletingLastPathComponent()) }
    @objc func openBackups() {
        if FileManager.default.fileExists(atPath: backupRoot.path) { NSWorkspace.shared.open(backupRoot) }
        else { appendLog(L.text("尚未创建备份目录。首次保存时会建立：", "Backup folder not created yet; it will be created on first save: ") + backupRoot.path) }
    }
    @objc func revealBackup() {
        if let url = latestBackup { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        else { appendLog(L.text("还没有备份。", "No backups yet.")) }
    }
    private func savePreferences() throws {
        var prefs = ["backup_root": backupRoot.path]
        if let url = latestBackup { prefs["latest_backup"] = url.path }
        let bytes = try JSONSerialization.data(withJSONObject: prefs, options: [.prettyPrinted, .sortedKeys])
        let parent = preferencesURL.deletingLastPathComponent()
        // Apply the same path checks and backup/atomic-write rules as the config engine.
        _ = try ConfigEngine.saveBatch([FileChange(path: preferencesURL, before: try ConfigEngine.snapshot(preferencesURL), after: bytes)], backupRoot: parent.appendingPathComponent("PreferenceBackups"))
    }
    private func updatePaths() {
        configLabel.stringValue = L.text("配置：", "Config: ") + configURL.path
        backupLabel.stringValue = L.text("备份位置：", "Backup location: ") + backupRoot.path + (latestBackup.map { L.text("  ·  最近：", "  · Latest: ") + $0.lastPathComponent } ?? "")
    }
    func directoryCondition(_ directory: URL) -> (Bool, String) {
        var current = directory
        var isDirectory: ObjCBool = false
        while !FileManager.default.fileExists(atPath: current.path, isDirectory: &isDirectory) {
            let parent = current.deletingLastPathComponent()
            if current.path == parent.path { return (false, L.text("无法找到可用父目录", "No accessible parent folder")) }
            current = parent
        }
        let mode = ((try? FileManager.default.attributesOfItem(atPath: current.path)[.posixPermissions]) as? NSNumber)?.intValue ?? 0
        guard isDirectory.boolValue && FileManager.default.isWritableFile(atPath: current.path) && mode & 0o222 != 0 else { return (false, L.text("需处理：目录不可写 ", "Action needed: folder not writable ") + current.path) }
        return (true, current == directory ? L.text("未验证：目录可访问，实际写入时核验权限", "Not verified: folder accessible; write access checked on save") : L.text("未验证：首次保存时建立目录并核验权限", "Not verified: created and checked on first save"))
    }
    @discardableResult
    func updateSaveConditions() -> Bool {
        let parent = configURL.deletingLastPathComponent()
        let mode = ((try? FileManager.default.attributesOfItem(atPath: configURL.path)[.posixPermissions]) as? NSNumber)?.intValue ?? 0
        saveConditionsValid = FileManager.default.isWritableFile(atPath: parent.path) && FileManager.default.isWritableFile(atPath: configURL.path) && mode & 0o222 != 0 && directoryCondition(backupRoot).0
        return saveConditionsValid
    }
    func environmentItems() -> [String] {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let local = configURL.deletingLastPathComponent()
        let cache = cacheURL ?? local.appendingPathComponent("models_cache.json")
        let files = FileManager.default
        let backup = directoryCondition(backupRoot)
        let preferences = directoryCondition(preferencesURL.deletingLastPathComponent())
        return [
            L.text("1. macOS：\(version.majorVersion >= 13 ? "正常" : "需处理，要求 macOS 13 或更新") · \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)", "1. macOS: \(version.majorVersion >= 13 ? "OK" : "Action needed: macOS 13 or later required") · \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"),
            L.text("2. 运行基础：正常 · 原生 AppKit，运行无需额外 SDK 或后台服务", "2. Runtime: OK · Native AppKit; no extra SDK or background service"),
            L.text("3. Codex 本地资料：\(files.fileExists(atPath: local.path) ? "存在" : "需处理，安装并运行 Codex 或选择资料路径") · \(local.path)", "3. Codex local data: \(files.fileExists(atPath: local.path) ? "Present" : "Action needed: run Codex or select data path") · \(local.path)"),
            L.text("4. 配置读取：\(loaded ? "正常" : "需处理，请选择可读取的有效配置") · \(configURL.path)", "4. Config: \(loaded ? "OK" : "Action needed: select a valid readable config") · \(configURL.path)"),
            L.text("5. 模型读取：\(loaded ? "正常，\(manager.models.count) 个模型" : "需处理，请刷新 Codex 缓存或导入官方 JSON") · \(loaded ? manager.sourceDescription : cache.path)", "5. Models: \(loaded ? "OK, \(manager.models.count) models" : "Action needed: refresh Codex cache or import official JSON") · \(loaded ? L.detail(manager.sourceDescription) : cache.path)"),
            L.text("6. 配置保存条件：\(saveConditionsValid ? "未验证，最终写入时核验" : "需处理，请检查配置及备份目录权限")", "6. Save conditions: \(saveConditionsValid ? "Not verified; checked on save" : "Action needed: check config and backup folder permissions")"),
            L.text("7. 备份位置：\(backup.1) · \(backupRoot.path)", "7. Backup location: \(backup.1) · \(backupRoot.path)"),
            L.text("8. 偏好位置：\(preferences.1) · \(preferencesURL.path)", "8. Preferences: \(preferences.1) · \(preferencesURL.path)")
        ]
    }
    @objc func showEnvironment() {
        let alert = NSAlert()
        alert.messageText = L.text("本地环境检测", "Local environment checks")
        alert.informativeText = environmentItems().joined(separator: "\n\n") + L.text("\n\n检测只读，不建立写入探针，不读取认证或聊天。处理缺项后点击重新读取。", "\n\nRead-only checks; no write probes, credentials or chats. Fix issues and reload.")
        alert.addButton(withTitle: L.text("知道了", "OK"))
        alert.runModal()
    }
    func appendLog(_ text: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        logView.string += "[\(formatter.string(from: Date()))] \(text)\n"
        logView.scrollToEndOfDocument(nil)
    }
    private func showError(_ error: Error) {
        appendLog(L.text("操作未完成：", "Action incomplete: ") + L.detail(error.localizedDescription))
        let alert = NSAlert()
        alert.messageText = L.text("操作未完成", "Action incomplete")
        alert.informativeText = L.detail(error.localizedDescription)
        alert.alertStyle = .warning
        alert.addButton(withTitle: L.text("知道了", "OK"))
        alert.runModal()
    }
    private func ask(_ title: String, details: String, accept: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = details
        alert.addButton(withTitle: accept)
        alert.addButton(withTitle: L.text("取消", "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        !hasPending || ask(L.text("关闭助手？", "Close helper?"), details: L.text("尚未保存的修改和输入草稿将被丢弃。", "Unsaved edits and drafts will be discarded."), accept: L.text("关闭", "Close"))
    }
}

enum UIError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

private extension NSBox {
    static func separator() -> NSBox { let box = NSBox(); box.boxType = .separator; return box }
}
