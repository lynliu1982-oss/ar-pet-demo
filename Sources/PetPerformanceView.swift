import SwiftUI
import RealityKit
import Combine
import Darwin
import QuartzCore

// No render-loop publishing. The settings page reads these fields once per second.
struct PetWorkload {
    var modelMS: Double?
    var scanMS: Double?
    var planMS: Double?
    var decisionMS: Double?
    var fetchMS: Double?
    var physics = false
    var cells = 0
    var decisions = 0
    var plans = 0
    var throwsCount = 0
}

private struct ProcessReading {
    let time = CACurrentMediaTime()
    var cpu: Double?
    var megabytes: Double?

    init() {
        var usage = rusage()
        if getrusage(RUSAGE_SELF, &usage) == 0 {
            let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
            let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
            cpu = user + system
        }
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let length = Int(count)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: length) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if result == KERN_SUCCESS { megabytes = Double(info.phys_footprint) / 1_048_576 }
    }
}

// Subscribed only while the panel is visible. These are RealityKit scene
// updates, not GPU-presented frames. CPU is process time per wall second.
@MainActor
private final class ProcessMonitor: ObservableObject {
    @Published var cpu = "—"
    @Published var memory = "—"
    @Published var rate = "—"
    private var updates = 0
    private var subscription: (any Cancellable)?

    func observe(_ scene: RealityKit.Scene) async {
        subscription = scene.subscribe(to: SceneEvents.Update.self) { [weak self] _ in
            self?.updates += 1
        }
        defer {
            subscription?.cancel()
            subscription = nil
            updates = 0
        }
        var previous = ProcessReading()
        while !Task.isCancelled {
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            let sample = ProcessReading()
            let dt = max(0.001,sample.time - previous.time)
            if let end = sample.cpu, let start = previous.cpu {
                cpu = String(format: "%.0f%%",max(0,end - start) * 100 / dt)
            } else { cpu = "—" }
            memory = sample.megabytes.map { String(format: "%.0f MB",$0) } ?? "—"
            rate = String(format: "%.0f 次/秒",Double(updates) / dt)
            updates = 0
            previous = sample
        }
    }
}

@MainActor
struct PetPerformanceView: View {
    @ObservedObject var pet: PetScene
    @StateObject private var monitor = ProcessMonitor()
    @Environment(\.dismiss) private var dismiss

    private func ms(_ value: Double?) -> String {
        value.map { String(format: "%.1f ms",$0) } ?? "—"
    }

    private func reading(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading,spacing: 3) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity,alignment: .leading)
    }

    private func feature(_ name: String, _ symbol: String, _ color: Color, _ on: Bool,
                         _ apply: @escaping (Bool) -> Void, _ detail: String) -> some View {
        Toggle(isOn: Binding(get: { on },set: apply)) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(color)
                    .frame(width: 30,height: 30).background(color.opacity(0.15),in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading,spacing: 3) {
                    Text(name).font(.subheadline.weight(.semibold))
                    Text(detail).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(.green)
    }

    var body: some View {
        let work = pet.workload
        let sample = pet.timing
        NavigationStack {
            List {
                Section {
                    HStack {
                        Label(pet.isClassic ? "8 号经典模式" : "功能对照测试",
                              systemImage: pet.isClassic ? "checkmark.circle.fill" : "slider.horizontal.3")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(pet.isClassic ? Color.green : Color.primary)
                        Spacer()
                        Button("全部关闭") { pet.disableExtras() }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("关闭全部开关，恢复 8 号经典模式")
                    }
                    HStack(spacing: 8) {
                        reading("App CPU", monitor.cpu)
                        reading("内存占用", monitor.memory)
                        reading("场景更新", monitor.rate)
                    }
                    HStack(spacing: 8) {
                        reading("观测时间", String(format: "%.0f 秒",sample.seconds))
                        reading("最长间隔", sample.seconds > 0 ? ms(sample.longest * 1000) : "—")
                        reading("超过 100 ms", "\(sample.stalls) 次")
                    }
                    HStack {
                        Text("模型缓存 \(pet.cachedModels) 个 · 最近加载 \(ms(work.modelMS))")
                        .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("重新计时") { pet.restartTiming() }.buttonStyle(.borderless).font(.caption)
                    }
                } footer: {
                    Text("切换开关会重新计时。收起面板后仍记录场景更新间隔。CPU 100% 表示一个核心。")
                }
                Section {
                    feature("智能绕障寻路","point.topleft.down.curvedto.point.bottomright.up",.cyan,
                            pet.navigationEnabled,pet.setNavigationEnabled,pet.navigationEnabled ?
                            (pet.hasNavigationHardware ? "地图 \(ms(work.scanMS)) · 规划 \(ms(work.planMS))\n\(work.cells) 个可走格 · 已规划 \(work.plans) 次" : "本设备不支持 LiDAR 寻路")
                            : "普通行走，支持点地面和喊“过来”")
                    feature("自主陪伴","heart.fill",.pink,pet.companionEnabled,pet.setCompanionEnabled,
                            pet.companionEnabled ? "\(pet.companionActivity.isEmpty ? "待机" : pet.companionActivity) · 决策 \(work.decisions) 次\n最近选择 \(ms(work.decisionMS))" :
                                "暂停自主动作，保留坐下和趴下")
                    feature("扔球捡球","tennisball.fill",.orange,pet.ballAvailable && pet.fetchEnabled,pet.setFetchEnabled,
                            pet.ballAvailable ? (pet.fetchEnabled ?
                                "物理模拟\(work.physics ? "运行中" : "已停") · 抛球 \(work.throwsCount) 次\n最近选点 \(ms(work.fetchMS))" : "已关闭，停止球体物理模拟") :
                                pet.ballRequirement)
                        .disabled(!pet.ballAvailable)
                    feature("暂停动作库","pause.circle.fill",.mint,!pet.bankEnabled,pet.setBankPaused,
                            pet.bankEnabled ? "8 号自带 20 段 · 缓存 \(PetMotionBank.cachedCount) 段\n最近准备 \(ms(PetMotionBank.lastMS))" :
                                "动作库和捡球已暂停，保留基础动作")
                    feature("寻路调试地图","map.fill",.purple,pet.navigationDebug,pet.setDebugEnabled,
                            pet.navigationEnabled ? (pet.navigationDebug ? "最近障碍 \(pet.obstacleCells) 格" : "显示障碍、目标和路线") : "需要开启自动寻路")
                        .disabled(!pet.navigationEnabled)
                } footer: {
                    Text("捡球可单独测试，会使用深度和路线计算。调试地图需要先开启智能绕障。设置自动保存。")
                }
            }
            .navigationTitle("功能与性能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .task { await monitor.observe(pet.view.scene) }
    }
}
