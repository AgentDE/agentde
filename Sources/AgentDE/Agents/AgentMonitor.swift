import AppKit
import Darwin

/// One entry from Claude Code's live session registry (`~/.claude/sessions/<pid>.json`).
struct ClaudeSessionEntry: Decodable {
    var pid: Int32
    /// When Claude's process started ("Sun Nov 15 23:26:45 2026", UTC): tells a reused pid from the real one.
    var procStart: String? = nil
    var sessionId: String?
    var name: String?
    /// "user" (named with /rename), "auto" (Claude named it from the conversation) or "derived" (made from the
    /// folder, like "my-repo-25"). The reader moves a derived name to `derivedName`: it isn't a name.
    var nameSource: String?
    var derivedName: String?
    var status: String?
    var cwd: String?
    /// "interactive" or "bg" (background session, e.g. from `/fork` or `claude --bg`).
    var kind: String?
    /// Background sessions' short id, the one `claude attach` takes.
    var jobId: String?
    /// Set while `status` is `waiting`: what the session needs from you.
    var waitingFor: String?
    /// A spare: an idle session Claude's daemon keeps started so the next resume or `--bg` is instant. It
    /// registers as a background session named after its job id.
    var spare: Bool?
    /// The Claude Code version this session runs ("2.1.318"). Filled from the process's executable when the
    /// registry leaves it out (`ClaudeVersion.running(pid:)`).
    var version: String?
    /// Made from an agent's own hook report (`HookStatus`), not Claude's registry: not necessarily Claude.
    var fromHook: Bool?
}

/// Reads Claude's session registry, decoding only the files that changed since the last read.
final class SessionRegistryReader {
    private let dir: URL
    private var cache: [String: (modified: Date, size: Int, entry: ClaudeSessionEntry?)] = [:]
    /// Files decoded so far, for tests.
    private(set) var decodes = 0

    init(dir: URL) { self.dir = dir }

    /// Every registry entry, live or not (callers check the pid).
    func read() -> [ClaudeSessionEntry] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? []
        var entries: [ClaudeSessionEntry] = []
        var seen = Set<String>()
        for file in files where file.pathExtension == "json" {
            let values = try? file.resourceValues(forKeys: keys)
            let modified = values?.contentModificationDate ?? .distantPast, size = values?.fileSize ?? -1
            seen.insert(file.path)
            if let cached = cache[file.path], cached.modified == modified, cached.size == size {
                if let entry = cached.entry { entries.append(entry) }
                continue
            }
            decodes += 1
            var entry = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ClaudeSessionEntry.self, from: $0) }
            if entry?.nameSource == "derived", let name = entry?.name { entry?.derivedName = name; entry?.name = nil }
            cache[file.path] = (modified, size, entry)
            if let entry { entries.append(entry) }
        }
        cache = cache.filter { seen.contains($0.key) }
        return entries
    }
}

/// Polls Claude Code's session registry and maps each live session onto the tab whose process tree contains it.
/// No hooks or configuration needed: Claude keeps the registry current itself.
final class AgentMonitor {
    private weak var store: Store?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "agentde.agent-monitor", qos: .utility)
    private let registry = SessionRegistryReader(dir: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/sessions"))
    private var ticks = 0
    /// Background jobs already decided on. Jobs present at launch count as decided, so only sessions that
    /// appear while AgentDE runs can become tabs. Undecided ones are retried for up to 90 seconds.
    private var resolvedJobs: Set<String>?
    private var firstSeen: [String: Date] = [:]
    /// Each agent's session scanner, for Recent (Claude's and Codex's built in).
    private let sessionScanners = Agents.all.compactMap { agent in agent.sessionScanner().map { (agent: agent.id, scanner: $0) } }
    /// The slow scans (recent transcripts, Codex's threads, the installed Claude Code) run here, so a status
    /// tick never waits on them: at launch they can take many seconds, and the dots would wait too.
    private let scanQueue = DispatchQueue(label: "agentde.agent-monitor.scans", qos: .utility)
    private var scanning = false

    /// What a tick needs from the main thread. The main thread refreshes it at the end of each tick, so the
    /// monitor never waits on the main thread (which can be busy drawing terminals).
    private struct Inputs {
        var shellPids: [pid_t: UUID] = [:]
        /// Tabs whose agent reports through its own hooks (not Claude): its id and executable's name.
        var hookAgents: [UUID: (id: String, executable: String)] = [:]
        /// When you last sent a prompt in each of those tabs.
        var prompts: [UUID: Date] = [:]
        var showRecent = false
        var recentDays = 14.0
        var showCodex = false
    }
    private let inputsLock = NSLock()
    private var _inputs = Inputs()
    private var inputs: Inputs {
        get { inputsLock.lock(); defer { inputsLock.unlock() }; return _inputs }
        set { inputsLock.lock(); _inputs = newValue; inputsLock.unlock() }
    }
    /// Which tab's shell each Claude process descends from, kept until the tabs' shells change.
    private var owners: [pid_t: UUID?] = [:]
    private var ownersFor: [pid_t: UUID] = [:]
    /// Versions read from processes' executables, for registry entries without one.
    private var versionsByPid: [pid_t: String] = [:]
    /// Each tab's last report from its own agent (not one nested under it), kept while that agent runs.
    private var tabReports: [UUID: HookStatus.Report] = [:]
    /// Codex reviews permission requests itself before asking (`CodexAgent.autoReview`), checked every 30 s.
    private var codexAutoReview = false

    init(store: Store) {
        self.store = store
    }

    /// Main thread only.
    private func refreshInputs(from store: Store) {
        var hookAgents: [UUID: (id: String, executable: String)] = [:]
        for tab in store.groups.flatMap(\.tabs) where tab.kind == .agent {
            guard let agent = Agents.of(tab), agent.definition.id != ClaudeAgent.id,
                  let word = agent.definition.command.split(separator: " ").first else { continue }
            hookAgents[tab.id] = (agent.definition.id, (String(word) as NSString).lastPathComponent)
        }
        let prompts = Dictionary(uniqueKeysWithValues: hookAgents.keys.compactMap { id in
            store.terminals.session(id)?.lastSubmitAt.map { (id, $0) }
        })
        inputs = Inputs(shellPids: store.terminals.shellPids, hookAgents: hookAgents, prompts: prompts, showRecent: store.settings.showRecentSessions,
                        recentDays: store.settings.recentSessionDays, showCodex: store.settings.showCodexSessions)
    }

    func start() {
        if let store { refreshInputs(from: store) }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 1.0, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        let inputs = self.inputs
        let shellPids = inputs.shellPids
        if shellPids != ownersFor { owners = [:]; ownersFor = shellPids }
        var matches: [UUID: ClaudeSessionEntry] = [:]
        var jobs: [String: ClaudeSessionEntry] = [:]
        var liveIds = Set<String>()
        var livePids = Set<pid_t>()
        // A registry file left by a crash or reboot can name a pid that's now another process: it must have started
        // when the file says.
        for var entry in registry.read() where kill(entry.pid, 0) == 0 && ProcessTree.started(entry.pid, at: entry.procStart) {
            livePids.insert(entry.pid)
            if ClaudeVersion.valid(entry.version) == nil {
                if versionsByPid[entry.pid] == nil { versionsByPid[entry.pid] = ClaudeVersion.running(pid: entry.pid) ?? "" }
                entry.version = versionsByPid[entry.pid].flatMap { $0.isEmpty ? nil : $0 }
            }
            if let id = entry.sessionId { liveIds.insert(id) }
            // Background sessions run under Claude's daemon, which lives in the process tree of whichever
            // tab's `claude` started it, so they're matched by job id, never by ancestry.
            if entry.kind == "bg" {
                if let job = entry.jobId { jobs[job] = entry }
            } else {
                let owner = owners[entry.pid] ?? owningTab(of: entry.pid, shellPids: shellPids)
                owners.updateValue(owner, forKey: entry.pid)   // "no owner" is remembered too
                if let owner { matches[owner] = entry }
            }
        }
        // Agents that report through their own hooks (`HookStatus`): counted only while the reporting pid runs
        // inside that tab, and never over what Claude's registry says for it.
        if ticks % 30 == 1 { codexAutoReview = CodexAgent.autoReview() }
        var reports = HookStatus.read()
        // A file removed because a nested agent wrote it and exited: the tab's own agent's last report stands.
        for (tab, previous) in tabReports where reports[tab] == nil && kill(previous.pid, 0) == 0 { reports[tab] = previous }
        // An agent the tab's agent started itself (`codex exec` from Codex, say) inherits the tab's status file and
        // writes its own state and session there: that isn't the tab's agent, whose last report still stands.
        var processes: [pid_t: ProcessTree.Info]?
        for (tab, report) in reports {
            guard let executable = inputs.hookAgents[tab]?.executable else { continue }
            if processes == nil { processes = ProcessTree.snapshot() }
            if Self.isNested(report.pid, named: executable, in: processes ?? [:]) {
                if let previous = tabReports[tab], kill(previous.pid, 0) == 0 { reports[tab] = previous } else { reports[tab] = nil }
            }
        }
        for (tab, report) in reports where !(processes.map { Self.isNested(report.pid, named: inputs.hookAgents[tab]?.executable ?? "", in: $0) } ?? false) {
            tabReports[tab] = report
        }
        tabReports = tabReports.filter { reports[$0.key] != nil }
        for (tab, report) in reports where matches[tab] == nil {
            let owner = owners[report.pid] ?? owningTab(of: report.pid, shellPids: shellPids)
            owners.updateValue(owner, forKey: report.pid)
            livePids.insert(report.pid)
            guard owner == tab else { continue }
            let settle: TimeInterval = inputs.hookAgents[tab]?.id == CodexAgent.id && codexAutoReview ? 20 : 0
            matches[tab] = ClaudeSessionEntry(pid: report.pid, sessionId: report.session, name: nil,
                                              status: HookStatus.status(of: report, settle: settle),
                                              cwd: nil, kind: nil, jobId: nil, waitingFor: report.detail, spare: nil, version: nil,
                                              fromHook: true)
        }
        // Every 10 s: agents that run in their tab but whose hooks don't reach AgentDE (`AgentHealth`).
        let problems = ticks % 10 == 5 ? Self.agentProblems(inputs: inputs, reporting: Set(matches.keys)) : nil
        owners = owners.filter { livePids.contains($0.key) }
        versionsByPid = versionsByPid.filter { livePids.contains($0.key) }
        let openRequests = OpenInViewer.pending()
        let backgroundBySession = Dictionary(jobs.values.compactMap { e in e.sessionId.map { ($0, e.jobId ?? "") } },
                                             uniquingKeysWith: { a, _ in a })
        if resolvedJobs == nil { resolvedJobs = Set(jobs.keys) }
        let newJobs = jobs.values.filter { !(resolvedJobs?.contains($0.jobId ?? "") ?? true) }
        for job in newJobs { if let id = job.jobId, firstSeen[id] == nil { firstSeen[id] = Date() } }
        // Ages are computed here, on the monitor queue that owns firstSeen, then handed to the main thread.
        let ages = Dictionary(newJobs.compactMap { job in job.jobId.map { ($0, Date().timeIntervalSince(firstSeen[$0] ?? Date())) } },
                              uniquingKeysWith: { a, _ in a })
        ticks += 1
        if ticks % 60 == 0 { DispatchQueue.main.async { [weak self] in self?.heartbeat() } }
        // The installed Claude Code every 3 minutes (the target of ~/.local/bin/claude, else `claude --version`)
        // and recent sessions every 30 s, both on the scan queue.
        let wantInstalled = ticks % 180 == 1
        let wantRecent = inputs.showRecent && ticks % 30 == 1
        if (wantInstalled || wantRecent), !scanning {
            scanning = true
            let days = inputs.recentDays, codex = inputs.showCodex, firstTick = ticks == 1
            let scanners = sessionScanners.filter { codex || $0.agent != CodexAgent.id }.map(\.scanner)
            scanQueue.async { [weak self] in
                let installed = wantInstalled ? ClaudeVersion.installed() : nil
                if firstTick { CodexAgent.checkNoDaemon() }
                let recent = wantRecent
                    ? scanners.flatMap { $0.scan(days: days) }.sorted { $0.lastActive > $1.lastActive }
                    : nil
                self?.queue.async { self?.scanning = false }
                DispatchQueue.main.async {
                    guard let store = self?.store else { return }
                    if let installed, installed != store.installedClaudeVersion {
                        DebugLog.log("installed Claude Code: \(installed)", "agent")
                        store.installedClaudeVersion = installed
                    }
                    if let recent, recent != store.recentSessions { store.recentSessions = recent }
                }
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let store = self?.store else { return }
            // `open` in a tab: show it in that tab's viewer. Another instance's requests wait for it (or a day).
            for request in openRequests where store.tab(request.tab) != nil {
                try? FileManager.default.removeItem(at: request.file)
                store.openInViewer(request.item, tab: request.tab, select: false)
            }
            store.refreshActivePullRequest()
            if backgroundBySession != store.liveBackgroundJobs { store.liveBackgroundJobs = backgroundBySession }
            for job in newJobs.sorted(by: { ($0.jobId ?? "") < ($1.jobId ?? "") }) {
                guard let id = job.jobId else { continue }
                let outcome = store.adoptBackgroundSession(job)
                if outcome == .notYet { continue }   // asked again next poll
                if outcome != .retryLater || (ages[id] ?? 0) > 90 {
                    self?.resolve(id)
                }
            }
            store.applyClaudeSessions(matches, jobs: jobs, trackedTabs: Set(shellPids.values))
            if let problems, problems != store.agentProblems {
                for (tab, problem) in problems where store.agentProblems[tab] != problem {
                    DebugLog.log("tab \(tab.uuidString.prefix(8)) agent problem: \(problem.title)", "agent")
                }
                store.agentProblems = problems
            }
            store.updateLiveSessions(liveIds)
            self?.refreshInputs(from: store)
        }
    }

    /// Whether `pid` runs under another process of the same name (an agent the tab's agent started), up to 12 levels.
    static func isNested(_ pid: pid_t, named executable: String, in processes: [pid_t: ProcessTree.Info]) -> Bool {
        guard !executable.isEmpty else { return false }
        var current = processes[pid]?.parent ?? 0
        for _ in 0..<12 {
            guard current > 1, let info = processes[current] else { return false }
            if info.name == executable { return true }
            current = info.parent
        }
        return false
    }

    /// For each tab running a hook-reporting agent: its agent process (the oldest one named like its command, on
    /// the tab's terminal) and what's wrong if its hooks aren't reporting.
    private static func agentProblems(inputs: Inputs, reporting: Set<UUID>) -> [UUID: AgentHealth.Problem] {
        guard !inputs.hookAgents.isEmpty else { return [:] }
        let processes = ProcessTree.snapshot()
        var problems: [UUID: AgentHealth.Problem] = [:]
        var registered: [String: Bool?] = [:]
        for (shell, tab) in inputs.shellPids {
            guard let agent = inputs.hookAgents[tab], !reporting.contains(tab) else { continue }
            let started = ProcessTree.descendants(of: shell, in: processes)
                .filter { processes[$0]?.name == agent.executable }
                .compactMap { pid in ProcessTree.startTime(pid).map { (pid, $0) } }
                .min { $0.1 < $1.1 }
            guard let (pid, start) = started else { continue }
            let file = AgentHealth.hooksFile(agent: agent.id)
            let isRegistered = file.map { f in registered[f] ?? { let r = AgentHealth.registered(f); registered[f] = r; return r }() } ?? nil
            let prompt = inputs.prompts[tab].flatMap { $0 > start ? Date().timeIntervalSince($0) : nil }
            if let problem = AgentHealth.problem(agent: agent.id, arguments: ProcessTree.arguments(of: pid),
                                                 age: Date().timeIntervalSince(start), sincePrompt: prompt, reporting: false, hooksFile: file,
                                                 hooksRegistered: isRegistered, noDaemonSupported: CodexAgent.noDaemon) {
                problems[tab] = problem
            }
        }
        return problems
    }

    private func resolve(_ job: String) {
        queue.async { [weak self] in
            self?.resolvedJobs?.insert(job)
            self?.firstSeen[job] = nil
        }
    }

    private var lastHeartbeat: (at: Date, cpu: Double)?

    /// Once a minute: memory, CPU over the last minute, live terminals, and any tab with heavy output.
    private func heartbeat() {
        guard let store else { return }
        let stats = DebugLog.processStats()
        let now = Date()
        let cpuPercent = lastHeartbeat.map { (stats.cpuSeconds - $0.cpu) / now.timeIntervalSince($0.at) * 100 } ?? 0
        lastHeartbeat = (now, stats.cpuSeconds)
        let counts = store.terminals.takeOutputCounts()
        let busy = store.runtime.values.filter { $0.state == .working }.count
        var line = String(format: "rss=%.0fMB cpu=%.1f%% terminals=%d working=%d", stats.rssMB, cpuPercent, counts.count, busy)
        let heavy = counts.filter { $0.value > 500_000 }.sorted { $0.value > $1.value }
        for (id, bytes) in heavy.prefix(5) {
            let name = store.tab(id).map { store.title(for: $0) } ?? id.uuidString.prefix(8).description
            line += String(format: " | heavy output: %@ %.1fMB/min", name, Double(bytes) / 1_048_576)
        }
        // Shells this app started that no tab owns any more (they shouldn't exist; log them if they do). Nothing
        // is reaped here: the app's other children are Foundation `Process`es (git, gh, mdfind), which reap
        // themselves, and taking their exit status would leave `waitUntilExit` waiting forever.
        let owned = Set(store.terminals.shellPids.keys)
        let orphans = ProcessTree.ownChildren().filter { !owned.contains($0) && !ProcessTree.isZombie($0) }
        if !orphans.isEmpty { line += " | shells with no tab: " + orphans.map(String.init).joined(separator: ",") }
        DebugLog.log(line, "heartbeat")
    }

    private func owningTab(of pid: pid_t, shellPids: [pid_t: UUID]) -> UUID? {
        ProcessTree.owner(of: pid, shells: shellPids)
    }
}
