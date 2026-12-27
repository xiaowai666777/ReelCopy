//
//  ShutdownHandler.swift
//  ReelCopy（拓卡）
//
//  SIGINT / SIGTERM 兜底：供命令行运行 swift run 时保存设置、关闭设备监听。
//  （Xcode / Finder 正常退出走 AppKit 生命周期，无需本类）
//

import Dispatch
import Foundation

final class ShutdownHandler {

    static let shared = ShutdownHandler()

    private let queue = DispatchQueue(label: "com.reelcopy.shutdown", qos: .userInitiated)
    private var sources: [DispatchSourceSignal] = []
    private var handlers: [() -> Void] = []
    private var installed = false

    private init() {}

    /// 注册退出回调（按注册顺序同步执行）
    func onShutdown(_ handler: @escaping () -> Void) {
        handlers.append(handler)
    }

    /// 安装信号监听
    func install() {
        guard !installed else { return }
        installed = true

        for sig in [SIGINT, SIGTERM] {
            _ = signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler { [weak self] in
                guard let self else { exit(0) }
                for handler in self.handlers {
                    handler()
                }
                exit(0)
            }
            source.resume()
            sources.append(source)
        }
    }
}
