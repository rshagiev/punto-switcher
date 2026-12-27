import SwiftUI
import AppKit
import Carbon
import UniformTypeIdentifiers
import ServiceManagement
import PuntoCore

struct SettingsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var activity: LocalActivity
    let engine: KeyboardEngine
    @ObservedObject var updates: Updates
    @ObservedObject var analytics: UsageAnalytics
    let support: SupportPrompt
    let onLunaDemo: () -> Void
    let onPermissionSetup: () -> Void
    let onCancelSetup: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var codex = CodexConnection()
    private var section: String { settings.selectedSection }
    let guideProgress: GuideProgress
    @State private var newRule = false
    @State private var showHelp = false
    @State private var showAnalytics = false
    @State private var period = TodayView.Period.day
    @State private var editing: UserRule?
    @State private var login = SMAppService.mainApp.status == .enabled
    private let panes = [("Сегодня","chart.bar.xaxis"),("Основные","keyboard"),("Шорткаты","command"),("Правила","text.badge.checkmark"),("Профили","app.badge"),("Звуки","speaker.wave.2"),("Luna","sparkles"),("О программе","info.circle")]
    private var dark: Bool { colorScheme == .dark }
    // Opaque neutral surfaces prevent the wallpaper from tinting grouped settings.
    private var detailSurface: Color { dark ? Color(white: 0.125) : Color(white: 0.96) }
    private var sidebarSurface: Color { dark ? Color(white: 0.165) : Color(white: 0.92) }
    private var cardSurface: Color { dark ? Color(white: 0.165) : .white }
    private var keySurface: Color { dark ? Color(white: 0.23) : Color(white: 0.95) }
    private var border: Color { Color.primary.opacity(dark ? 0.12 : 0.09) }

    var body: some View {
        NavigationSplitView {
            VStack(alignment:.leading,spacing:20) {
                HStack(spacing:10) {
                    Image(systemName:"character.cursor.ibeam").font(.system(size:25,weight:.medium)).foregroundStyle(.white).frame(width:44,height:44).background(.blue.gradient,in:RoundedRectangle(cornerRadius:12))
                    VStack(alignment:.leading,spacing:3) { Text("Punto Native").font(.headline); Text("Раскладка под рукой").font(.caption).foregroundStyle(.secondary) }
                }.padding(.horizontal,14).padding(.top,22)
                List(selection:$settings.selectedSection) { ForEach(panes,id:\.0) { name,icon in Label(name,systemImage:icon).tag(name).padding(.vertical,4) } }.listStyle(.sidebar).scrollContentBackground(.hidden)
                HStack {
                    Label(keyboardStatus, systemImage: settings.running ? "checkmark.circle.fill" : "lock.fill")
                        .font(.caption)
                        .foregroundStyle(settings.running ? .green : .orange)
                    Spacer()
                    if updates.isConfigured { UpdateStatusButton(updates: updates) }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
            }.background(sidebarSurface).navigationSplitViewColumnWidth(min:205,ideal:220,max:250)
        } detail: {
            VStack(alignment:.leading,spacing:0) {
                VStack(alignment:.leading,spacing:5) {
                    HStack(spacing:9) {
                        if let icon = panes.first(where: { $0.0 == section })?.1 {
                            Image(systemName:icon)
                                .font(.system(size:24,weight:.semibold))
                                .foregroundStyle(.primary)
                                .accessibilityHidden(true)
                        }
                        Text(section).font(.system(size:26,weight:.bold))
                    }
                    Text(subtitle).foregroundStyle(.secondary).font(.callout)
                }.padding(26)
                if let blocker = settings.keyboardBlocker {
                    keyboardSetupCard(blocker).padding(.horizontal,26).padding(.bottom,12)
                }
                else if !settings.running {
                    HStack { Label("Обработка клавиатуры приостановлена",systemImage:"pause.circle"); Spacer(); Button("Начать работу") { engine.start() } }.padding(16).background(.quaternary,in:RoundedRectangle(cornerRadius:12)).padding(.horizontal,26)
                }
                content
                if !settings.message.isEmpty && settings.message != "Готов к работе" { Text(settings.message).font(.caption).foregroundStyle(.secondary).padding(.horizontal,26).padding(.bottom,14) }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).background(section == "Сегодня" ? Color(nsColor:.windowBackgroundColor) : detailSurface)
        }.frame(minWidth:810,minHeight:600)
        .onAppear { offerAnalytics() }
        .onChange(of: settings.running) { _, _ in offerAnalytics() }
        .sheet(isPresented: $showAnalytics) {
            AnalyticsConsentView(existing: analytics.existingInstall, version: analytics.displayVersion, onDone: setAnalytics)
                .onExitCommand { showAnalytics = false }
        }
        .sheet(isPresented:$showHelp) { HelpView(settings:settings) }
        .sheet(isPresented:$settings.showConversionDiagnostics) {
            ConversionDiagnosticsView(diagnostics: engine.conversionDiagnostics, makeReport: engine.conversionReport(example:))
        }
        .sheet(isPresented:$newRule) { RuleEditor(rule:editing ?? UserRule(text:"")) { rule in
            if let i = settings.value.rules.firstIndex(where:{$0.id == rule.id}) { settings.value.rules[i] = rule }
            else { settings.value.rules.append(rule) }
        } }
    }
    var subtitle: String {
        switch section {
        case "Сегодня": return "Статистика на этом Mac"
        case "Основные": return "Русский и английский в привычных приложениях."
        case "Шорткаты": return "Назначьте клавиши для быстрых действий."
        case "Правила": return "Какие слова исправлять, а какие оставлять как есть."
        case "Профили": return "Отдельный режим переключения для каждого приложения."
        case "Luna": return "Исправление ошибок по вашему запросу."
        case "Звуки": return "Звуковая обратная связь при работе с текстом."
        default: return "Нативное приложение для macOS."
        }
    }
    private var keyboardStatus: String {
        if settings.running { return "Работает" }
        if case .permission = settings.keyboardBlocker { return "Нужен доступ" }
        return "Приостановлен"
    }

    private func keyboardSetupCard(_ blocker: KeyboardStartBlocker) -> some View {
        let title: String
        let detail: String
        let button: String
        switch blocker {
        case .permission(let permission):
            let waiting = settings.pendingPermission == permission
            title = waiting ? "Проверяем доступ к клавиатуре" : "Настройка клавиатуры"
            if permission == .postEvents && !waiting {
                detail = "Подтвердите запрос macOS, чтобы Punto мог подставлять исправленный текст."
                button = "Запросить доступ"
            } else {
                if permission.usesOverride {
                    detail = waiting
                        ? "Когда macOS разрешит доступ, Punto начнёт работу. Если вы отменили запрос, откройте настройки ещё раз."
                        : "Чтобы исправлять текст при наборе, Punto нужен доступ к клавиатуре. Откроется раздел «\(permission.paneName)»."
                } else {
                    detail = "В разделе «\(permission.paneName)» включите Punto Native. Если его нет в списке, нажмите «+» и выберите \(Bundle.main.bundleURL.lastPathComponent)."
                }
                button = waiting ? "Открыть настройки ещё раз" : "Настроить Punto"
            }
        case .originalPuntoRunning:
            title = "Работает Punto Яндекса"
            detail = "Завершите Punto Яндекса, чтобы запустить Punto Native."
            button = "Начать работу"
        case .eventTapUnavailable:
            title = "Клавиатура ещё недоступна"
            detail = "Если macOS предложила перезапустить Punto после выдачи доступа, подтвердите перезапуск."
            button = "Проверить снова"
        }
        return VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: "hand.raised.fill").font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary)
            if case .permission(let permission) = blocker,
               permission.usesOverride && (permission != .postEvents || settings.pendingPermission == permission) {
                if settings.pendingPermission == permission {
                    ScrollView { OverrideSteps(progress: guideProgress) }
                        .frame(maxHeight: 290)
                } else {
                    Label("«+» → Recently Requested → PuntoNative", systemImage: "plus.circle.fill")
                        .font(.callout.bold()).foregroundStyle(Color.accentColor)
                }
            }
            HStack {
                Button(button, action: onPermissionSetup).buttonStyle(.borderedProminent)
                if case .permission = blocker {
                    Button("Показать в Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                    if settings.pendingPermission != nil {
                        Button("Позже", action: onCancelSetup)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder var content: some View {
        switch section {
        case "Сегодня":
            TodayView(activity: activity, support: support, period: $period,
                      setupComplete: settings.running && !showAnalytics &&
                          (analytics.existingInstall || !analytics.isConfigured || analytics.choice != nil))
        case "Основные": general
        case "Шорткаты": shortcuts
        case "Правила": rules
        case "Профили": profiles
        case "Luna": luna
        case "Звуки": sounds
        default: about
        }
    }
    private func offerAnalytics() {
        guard settings.running, analytics.isConfigured, analytics.choice == nil else { return }
        settings.selectedSection = "Сегодня"
        showAnalytics = true
    }

    private func setAnalytics(_ enabled: Bool) {
        analytics.setChoice(enabled)
        analytics.start(keyboardReady: settings.running)
        showAnalytics = false
    }
    private func lunaShortcut(_ title:String,index:Int) -> some View {
        LabeledContent(title) {
            HStack(spacing:8) {
                Button { engine.beginShortcutRecording(index) } label: {
                    Text(settings.recording == index ? (settings.recordingPreview ?? "Нажмите сочетание…") : shortcutLabel(settings.value.shortcuts[index]))
                        .frame(minWidth:130)
                }.disabled(!settings.running)
                .help("Нажмите и введите своё сочетание. Escape отменяет запись.")
                if settings.recording == index {
                    Button("Отмена") { engine.cancelShortcutRecording() }
                }
            }
        }
    }
    var luna: some View {
        Form {
            Section {
                HStack(spacing:12) {
                    if codex.status == .checking { ProgressView().controlSize(.small).frame(width:24) }
                    else {
                        Image(systemName:codex.status == .connected ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .font(.system(size:22)).foregroundStyle(codex.status == .connected ? .green : .orange)
                    }
                    VStack(alignment:.leading,spacing:4) {
                        Text(codex.title).font(.headline)
                        Text(codex.detail).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Проверить") { codex.refresh() }.disabled(codex.status == .checking)
                        .help("Проверить установку Codex и вход в аккаунт. Запрос к модели не отправляется.")
                }.padding(.vertical,4)
                if codex.status == .missing || codex.status == .signedOut || codex.status == .unavailable {
                    Text("В Терминале выполните codex login, завершите вход в браузере и нажмите «Проверить». Если команда не найдена, сначала установите Codex CLI.")
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Toggle("Корректура с Luna",isOn:$settings.value.lunaEnabled)
            }
            Section {
                Picker("Модель",selection:$settings.value.lunaModel) {
                    ForEach(LunaClient.Model.allCases,id:\.self) { model in Text(model.title).tag(model) }
                }
            } footer: {
                Text("Доступность выбранной модели проверяется кнопкой «Попробовать на примере».")
            }
            Section {
                lunaShortcut("Исправить сразу",index:4)
                lunaShortcut("Проверить перед заменой",index:5)
            } header: { Text("Команды") } footer: {
                Text("Выделите текст или поставьте курсор в абзац. В окне сравнения можно отключать отдельные правки кликом.")
            }
            Section {
                Button("Попробовать на примере",action:onLunaDemo)
                    .disabled(!settings.value.lunaEnabled || codex.status != .connected)
                Text("Проверит ответ Luna на готовом тексте. Расходует лимиты Codex.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                DisclosureGroup("Как это работает") {
                    Text("Luna сохраняет смысл и манеру речи. Текст отправляется только по вашей команде. Если продолжите ввод или смените поле, автоматической замены не будет.")
                    Text("Отмена и последнее исправление доступны через меню Punto. Используется ваш аккаунт Codex; отдельный API-ключ не нужен.")
                    Text("Статус сверху подтверждает локальный вход в Codex. Кнопка с примером проверяет доступ к модели и соединение.")
                }.font(.callout).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped).scrollContentBackground(.hidden)
        .onAppear { codex.refresh() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            if section == "Luna" { codex.refresh() }
        }
    }
    var general: some View {
        Form {
            Section {
                Toggle("Переключать раскладку автоматически",isOn:$settings.value.automatic).onChange(of:settings.value.automatic) { _,_ in engine.reset(); engine.onStatus?() }
                Toggle("Запоминать раскладку в приложениях",isOn:$settings.value.rememberLayout)
                Toggle("Показывать раскладку после исправления",isOn:$settings.value.showConversionFeedback).onChange(of:settings.value.showConversionFeedback) { _,enabled in if !enabled { engine.feedback.hide() } }
                Toggle("Переключать раскладку при конвертации выделения",isOn:$settings.value.switchAfterSelection)
                Toggle("Запускать при входе в macOS",isOn:$login).onChange(of:login) { _,v in settings.setLogin(v); login = SMAppService.mainApp.status == .enabled }
                if !settings.loginError.isEmpty { Text(settings.loginError).foregroundStyle(.red).font(.caption) }
            }
            if analytics.isConfigured {
                Section("Конфиденциальность") {
                    Toggle("Делиться данными об использовании",
                           isOn: Binding(get: { analytics.choice == true }, set: setAnalytics))
                    AnalyticsDetails()
                }
            }
            Section("Раскладки клавиатуры") {
                Picker("Русская",selection:$settings.value.russian) { layoutOptions(russian:true) }
                Picker("Английская",selection:$settings.value.english) { layoutOptions(russian:false) }
                if !settings.value.canConvertLayout {
                    Text(Preferences.unsupportedConversionMessage)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Автопереключение") {
                Toggle("Не переключать по Tab и Enter",isOn:$settings.value.noTabEnter)
                Toggle("Не исправлять слово повторно после конвертации",isOn:$settings.value.noRepeatCorrection)
                Text("Не исправлять слово после нажатия:").foregroundStyle(.secondary)
                HStack { ForEach([(UInt16(51),"⌫"),(117,"⌦"),(123,"←"),(124,"→"),(126,"↑"),(125,"↓")],id:\.0) { key,label in
                    Toggle(label,isOn:Binding(get:{settings.value.cancelKeys.contains(key)},set:{ if $0 { settings.value.cancelKeys.insert(key) } else { settings.value.cancelKeys.remove(key) } })).toggleStyle(.button)
                } }
            }
        }.formStyle(.grouped).scrollContentBackground(.hidden)
    }
    @ViewBuilder func layoutOptions(russian: Bool) -> some View {
        ForEach(Layouts.all.compactMap { s -> (String,String)? in
            guard let id = Layouts.property(s,kTISPropertyInputSourceID), let name = Layouts.property(s,kTISPropertyLocalizedName) else { return nil }
            return (id,name)
        },id:\.0) { id,name in Text(["com.apple.keylayout.Russian":"Русская", "com.apple.keylayout.RussianWin":"Русская — ПК" ][id] ?? name).tag(id) }
    }
    private let shortcutRows: [(title: String, detail: String)] = [
        ("Автопереключение", "Включить или выключить"),
        ("Исправить слово или выделение", "Повторное нажатие отменяет исправление"),
        ("Сменить регистр", "Для выделенного текста"),
        ("Сменить раскладку", ""),
        ("Исправить сразу", "Применить исправление Luna"),
        ("Проверить перед заменой", "Посмотреть исправление Luna")
    ]

    var shortcuts: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                shortcutGroup("Раскладка и текст", indices: 0..<4)
                shortcutGroup("Luna", indices: 4..<6)
                HStack(alignment:.top,spacing:16) {
                    Text("Нажмите на шорткат, чтобы изменить его. Два быстрых нажатия записываются как ×2. Левая и правая стороны клавиатуры различаются. Esc отменяет запись. Двойной шорткат с обычной клавишей резервирует оба нажатия.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:0)
                    Button("По умолчанию") {
                        engine.cancelShortcutRecording()
                        settings.value.shortcuts = [Shortcut(),Shortcut(modifiers:Shortcut.option),Shortcut(key:6,modifiers:Shortcut.control | Shortcut.option),Shortcut(),Preferences.lunaShortcut,Preferences.lunaReviewShortcut]
                    }.controlSize(.regular)
                }
            }.padding(.horizontal,26).padding(.bottom,22)
        }
    }

    private func shortcutGroup(_ title: String, indices: Range<Int>) -> some View {
        VStack(alignment:.leading,spacing:8) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.leading,2)
            VStack(spacing:0) {
                ForEach(indices,id:\.self) { i in
                    if i != indices.lowerBound { Divider() }
                    HStack(spacing:10) {
                        VStack(alignment:.leading,spacing:3) {
                            Text(shortcutRows[i].title).font(.system(size:13.5,weight:.semibold))
                            if !shortcutRows[i].detail.isEmpty {
                                Text(shortcutRows[i].detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }.fixedSize(horizontal:false,vertical:true)
                        Spacer(minLength:6)
                        shortcutKey(i)
                        Button {
                            if settings.recording == i { engine.cancelShortcutRecording() }
                            settings.value.shortcuts[i] = Shortcut()
                        } label: {
                            Image(systemName:"xmark.circle").font(.system(size:13))
                                .foregroundStyle(.secondary).frame(width:24,height:28)
                        }.buttonStyle(.plain)
                            .opacity(settings.value.shortcuts[i].enabled ? 1 : 0)
                            .disabled(!settings.value.shortcuts[i].enabled)
                            .accessibilityHidden(!settings.value.shortcuts[i].enabled)
                            .help("Сбросить шорткат")
                            .accessibilityLabel("Сбросить: \(shortcutRows[i].title)")
                    }.frame(minHeight:60)
                }
            }.padding(.horizontal,14)
                .background(cardSurface,in:RoundedRectangle(cornerRadius:12))
                .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(border))
        }
    }

    private func shortcutKey(_ i: Int) -> some View {
        let shortcut = settings.value.shortcuts[i]
        let recording = settings.recording == i
        let assigned = shortcut.enabled
        let active = recording || assigned
        return Button {
            engine.beginShortcutRecording(i)
        } label: {
            Group {
                if recording {
                    Text(settings.recordingPreview ?? "Нажмите клавиши…")
                        .font(.system(size:12,weight:.medium))
                } else if assigned {
                    let label = shortcutLabel(shortcut)
                    if shortcut.physicalModifier != nil,
                       let split = label.firstIndex(of:" ") {
                        HStack(spacing:5) {
                            Text(String(label[..<split])).font(.system(size:11,weight:.medium)).foregroundStyle(.secondary)
                            Text(String(label[label.index(after:split)...])).font(.system(size:15,weight:.semibold))
                        }
                    } else {
                        Text(label).font(.system(size:16,weight:.semibold))
                    }
                } else {
                    Text("Назначить").font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
                }
            }.lineLimit(1).padding(.horizontal,8).frame(minWidth:112,minHeight:33)
                .background(recording ? Color.accentColor.opacity(0.15) : active ? keySurface : .clear,
                            in:RoundedRectangle(cornerRadius:7))
                .overlay(RoundedRectangle(cornerRadius:7)
                    .strokeBorder(recording ? Color.accentColor : Color.primary.opacity(0.16),
                                  style:StrokeStyle(lineWidth:1,dash:active ? [] : [3,3])))
                .contentShape(RoundedRectangle(cornerRadius:7))
        }.buttonStyle(.plain)
            .disabled(!settings.running)
            .help("Нажмите и введите сочетание. Esc отменяет запись.")
            .accessibilityLabel("\(shortcutRows[i].title): \(recording ? "Запись" : shortcutLabel(shortcut))")
    }

    var rules: some View {
        VStack(spacing:0) {
            Form {
                Toggle("Включить самообучение",isOn:$settings.value.learning)
                Toggle("Предлагать самообучение после отмены исправления",isOn:$settings.value.showLearningPrompt)
            }.formStyle(.grouped).scrollContentBackground(.hidden).frame(height:140)
            if settings.value.rules.isEmpty {
                ContentUnavailableView("Правил пока нет",systemImage:"text.badge.plus",description:Text("Добавьте слово, сочетание букв или регулярное выражение."))
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            } else { List {
                ForEach($settings.value.rules) { $rule in
                    HStack {
                        Toggle("Включено",isOn:$rule.enabled).labelsHidden()
                        VStack(alignment:.leading,spacing:4) { Text(rule.text).font(.system(.body,design:.monospaced)); Text("\(modeLabel(rule.mode)) · \(rule.switches ? "Менять раскладку" : "Не менять раскладку")").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button("Изменить") { editing = rule; newRule = true }.buttonStyle(.borderless)
                        Button("Удалить",systemImage:"minus.circle") { settings.value.rules.removeAll { $0.id == rule.id } }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }.padding(.vertical,5)
                }
            }.listStyle(.inset).scrollContentBackground(.hidden) }
            HStack { Button("Добавить правило",systemImage:"plus") { editing = nil; newRule = true }; Spacer(); Text("Правил: \(settings.value.rules.count)").foregroundStyle(.secondary).font(.caption) }.controlSize(.large).padding(24)
        }
    }
    var profiles: some View { AppProfilesView(settings:settings,engine:engine) }
    var sounds: some View {
        Form {
            Toggle("Использовать звуковые эффекты",isOn:$settings.value.sound)
            Section("Озвучивать события") {
                ForEach([("ru","Переход на русскую раскладку"),("en","Переход на английскую раскладку"),("selection","Конвертация выделенного текста"),("auto","Автопереключение"),("undo","Отмена автопереключения"),("keystroke","Нажатие клавиши"),("misprint","Опечатка")],id:\.0) { id,name in
                    HStack { Toggle(name,isOn:Binding(get:{settings.value.sounds.contains(id)},set:{ if $0 { settings.value.sounds.insert(id) } else { settings.value.sounds.remove(id) } })); Button("Прослушать",systemImage:"play.circle") { engine.sound(id) }.labelStyle(.iconOnly).buttonStyle(.borderless) }
                }
            }.disabled(!settings.value.sound)
        }.formStyle(.grouped).scrollContentBackground(.hidden)
    }
    var about: some View {
        Form {
            Section {
                LabeledContent("Версия",value:Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "Из исходников")
                LabeledContent("Платформа",value:"Swift · AppKit · SwiftUI")
                LabeledContent("Языковых правил",value:"\(engine.rules.count)")
                Text("Переключение раскладки работает на этом Mac. Luna отправляет выбранный текст в Codex по вашей команде. История набора не сохраняется.").foregroundStyle(.secondary)
            }
            Section("Сегодня") {
                TimelineView(.everyMinute) { time in
                    let day = ActivityHistory.dayKey(time.date, calendar: LocalActivity.localCalendar)
                    let totals = activity.snapshot.day(day)?.totals ?? ActivityCounts()
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("Набрано символов", value: totals.symbols.formatted())
                        LabeledContent("Автопереключений", value: totals.automatic.formatted())
                        LabeledContent("Ручных конвертаций", value: totals.manual.formatted())
                    }
                }
            }
            Section {
                Button("Помощь") { showHelp = true }
                Button("Диагностика…") { settings.showConversionDiagnostics = true }
                Link("GitHub", destination: SupportPrompt.repository)
                Button("Открыть папку настроек") { settings.flush(); NSWorkspace.shared.open(settings.folder) }
            }
            Section("Обновления") {
                if updates.isConfigured {
                    Toggle("Проверять обновления автоматически", isOn: $settings.value.checkUpdates)
                        .onChange(of: settings.value.checkUpdates) { _, enabled in
                            updates.setAutomaticChecks(enabled)
                        }
                    Button("Проверить обновления") { updates.check() }.disabled(!updates.canCheck)
                }
                Link("Версии на GitHub", destination: URL(string: "https://github.com/rshagiev/punto-switcher/releases")!)
            }
        }.formStyle(.grouped).scrollContentBackground(.hidden)
    }
}

func modeLabel(_ mode: UserRule.Mode) -> String {
    switch mode { case .exact:return "Полное совпадение";case .prefix:return "Начинается с";case .contains:return "Содержит";case .regex:return "Регулярное выражение" }
}
struct RuleEditor: View {
    @Environment(\.dismiss) var dismiss
    @State var rule: UserRule
    let save: (UserRule) -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:20) {
            Text("Правило переключения").font(.title2.bold())
            TextField("Слово или сочетание символов",text:$rule.text).textFieldStyle(.roundedBorder)
            Picker("Условие",selection:$rule.mode) { ForEach(UserRule.Mode.allCases,id:\.self) { Text(modeLabel($0)).tag($0) } }
            Toggle("Учитывать регистр",isOn:$rule.caseSensitive)
            Toggle("Менять раскладку при совпадении",isOn:$rule.switches)
            if !rule.text.isEmpty && !rule.valid { Text("Проверьте регулярное выражение").foregroundStyle(.red) }
            HStack { Spacer(); Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction); Button("Сохранить") { save(rule); dismiss() }.buttonStyle(.borderedProminent).disabled(!rule.valid).keyboardShortcut(.defaultAction) }
        }.padding(26).frame(width:420)
    }
}


struct HelpView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var settings: Settings
    var body: some View {
        VStack(alignment:.leading,spacing:20) {
            Text("Как пользоваться Punto Native").font(.title2.bold())
            GeometryReader { geometry in
              ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    entry("Исправить набранное слово", "Нажмите \(shortcutLabel(settings.value.shortcuts[1])). Повторное нажатие вернёт исходный текст. Можно исправить слово сразу после одного пробела.")
                    entry("Исправить выделение", "Выделите текст и нажмите то же сочетание. Для смены регистра используйте \(shortcutLabel(settings.value.shortcuts[2])). В терминале конвертация выделенного текста следует поведению вставки самого терминала.")
                    entry("Автопереключение", "Включается в меню Punto или в основных настройках. Исключения для слов задаются в разделе «Правила», для программ — в разделе «Профили».")
                    entry("Профили приложений", "В разделе «Профили» можно включить автоматическое переключение, оставить только ручное или полностью отключить Punto для отдельного приложения. Остальные приложения используют общие настройки.")
                    entry("Индикатор раскладки", "При обычном переключении используется системный индикатор macOS. После конвертации Punto на полсекунды показывает метку раскладки возле курсора. Её можно отключить в основных настройках.")
                    entry("Самообучение", "После двух отмен исправления одного слова Punto добавит его в правила, если самообучение включено. Слова короче трёх символов не запоминаются. Регистр учитывается.")
                    entry("Назначить сочетание", "Откройте «Шорткаты», нажмите кнопку нужной команды и новое сочетание. Если используются только модификаторы, отпустите все клавиши. Escape отменяет запись.")
                    entry("Если переключение недоступно", "Убедитесь, что работает только один Punto, а в настройках macOS новому приложению разрешён Универсальный доступ. Защищённые поля паролей и режим Secure Keyboard Entry не обрабатываются.")
                }.frame(width:max(0,geometry.size.width-24),alignment:.leading).padding(.trailing,24)
              }
            }
            HStack { Spacer(); Button("Готово") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(26).frame(width:540,height:590)
    }
    func entry(_ title: String, _ body: String) -> some View {
        VStack(alignment:.leading,spacing:6) { Text(title).font(.headline); Text(body).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
    }
}

func appModeLabel(_ mode: AppMode) -> String {
    switch mode {
    case .global: return "Как в общих настройках"
    case .automatic: return "Автоматически"
    case .manual: return "Только вручную"
    case .disabled: return "Отключено"
    }
}
