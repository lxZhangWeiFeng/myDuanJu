import Flutter
import UIKit
import DuanjuCore
import CFNetwork
import AVFoundation
import AVKit
import Network
import Photos
import MediaPlayer

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var originalBrightness: CGFloat?
  private let volumeView = MPVolumeView(frame: CGRect(x: -100, y: -100, width: 1, height: 1))
  private var mediaControls: MediaControls?
  private let networkMonitor = NWPathMonitor()
  private let networkQueue = DispatchQueue(label: "duanju.network.path")
  private var cachedNetworkType = "none"
  private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
  private var backgroundGeneration = 0
  private var airPlayPickerCoordinator: AirPlayPickerCoordinator?

  private var keyWindow: UIWindow? {
    UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
  }

  private var screen: UIScreen? { keyWindow?.screen }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    ZgjEnsureCoreLinked()
    networkMonitor.pathUpdateHandler = { [weak self] path in
      let type = path.status != .satisfied ? "none" : path.usesInterfaceType(.wifi) ? "wifi" : path.usesInterfaceType(.cellular) ? "cellular" : "other"
      DispatchQueue.main.async { self?.cachedNetworkType = type }
    }
    networkMonitor.start(queue: networkQueue)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MediaControls") {
      mediaControls = MediaControls(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "DeviceSettings") {
      let channel = FlutterMethodChannel(name: "duanju/device", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        if call.method == "playbackPower" {
          result(["lowMemory": false, "batterySaver": ProcessInfo.processInfo.isLowPowerModeEnabled])
          return
        }
        if call.method == "battery" {
          let device = UIDevice.current
          device.isBatteryMonitoringEnabled = true
          guard device.batteryLevel >= 0 else {
            result(nil)
            return
          }
          result(["level": Int((device.batteryLevel * 100).rounded()),
                  "charging": device.batteryState == .charging || device.batteryState == .full])
          return
        }
        let arguments = call.arguments as? [String: Any]
        switch call.method {
        case "networkType":
          result(self.cachedNetworkType)
          return
        case "showAirPlayPicker":
          DispatchQueue.main.async {
            guard let window = self.keyWindow else {
              result(false)
              return
            }
            self.airPlayPickerCoordinator?.cleanup()
            let frame = CGRect(
              x: window.bounds.midX - 24,
              y: window.bounds.midY - 24,
              width: 48,
              height: 48
            )
            let picker = AVRoutePickerView(frame: frame)
            picker.alpha = 0.01
            let coordinator = AirPlayPickerCoordinator(picker: picker)
            coordinator.onFinish = { [weak self, weak coordinator] in
              if let coordinator, self?.airPlayPickerCoordinator === coordinator {
                self?.airPlayPickerCoordinator = nil
              }
            }
            picker.delegate = coordinator
            self.airPlayPickerCoordinator = coordinator
            window.addSubview(picker)
            DispatchQueue.main.async {
              let button = picker.subviews.compactMap { $0 as? UIButton }.first
              guard let button else {
                coordinator.cleanup()
                result(false)
                return
              }
              button.sendActions(for: .touchUpInside)
              result(true)
              DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak coordinator] in
                guard let coordinator, !coordinator.didBeginPresenting else { return }
                coordinator.cleanup()
              }
            }
          }
          return
        case "beginBackgroundTask":
          if self.backgroundTask != .invalid { result(true); return }
          self.backgroundGeneration += 1
          let generation = self.backgroundGeneration
          self.backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "OfflineDownloads") { [weak self] in
            channel.invokeMethod("backgroundTaskExpiring", arguments: nil) { _ in
              self?.endDownloadBackgroundTask(generation: generation)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
              self?.endDownloadBackgroundTask(generation: generation)
            }
          }
          result(self.backgroundTask != .invalid)
          return
        case "endBackgroundTask":
          self.endDownloadBackgroundTask()
          result(nil)
          return
        case "requestVideoExport":
          self.requestPhotoAccess { allowed in
            if allowed { result(true) }
            else { result(FlutterError(code: "photo_permission", message: "未获得相册添加权限，请在系统设置中允许保存视频", details: nil)) }
          }
          return
        case "exportVideo":
          guard let source = arguments?["source"] as? String,
                source.hasPrefix("/"), source.lowercased().hasSuffix(".mp4") else {
            result(FlutterError(code: "invalid_video", message: "请选择完整的本地 MP4 视频", details: nil))
            return
          }
          let file = URL(fileURLWithPath: source)
          guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                values.isRegularFile == true, (values.fileSize ?? 0) > 0 else {
            result(FlutterError(code: "invalid_video", message: "本地视频不存在或为空，无法导出", details: nil))
            return
          }
          self.requestPhotoAccess { allowed in
            guard allowed else {
              result(FlutterError(code: "photo_permission", message: "未获得相册添加权限，请在系统设置中允许保存视频", details: nil))
              return
            }
            PHPhotoLibrary.shared().performChanges({
              PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file)
            }) { success, error in
              DispatchQueue.main.async {
                if success { result(nil) }
                else { result(FlutterError(code: "photo_export", message: "视频保存到系统相册失败，请检查相册权限与剩余空间", details: error?.localizedDescription)) }
              }
            }
          }
          return
        case "getBrightness":
          result(self.screen.map { Double($0.brightness) })
          return
        case "setBrightness":
          guard let screen = self.screen, let value = arguments?["brightness"] as? Double else {
            result(nil)
            return
          }
          if self.originalBrightness == nil { self.originalBrightness = screen.brightness }
          screen.brightness = CGFloat(min(max(value, 0.01), 1))
          result(true)
          return
        case "resetBrightness":
          if let original = self.originalBrightness { self.screen?.brightness = original }
          self.originalBrightness = nil
          result(true)
          return
        case "volume":
          result(Double(AVAudioSession.sharedInstance().outputVolume))
          return
        case "setVolume":
          if let value = arguments?["volume"] as? Double {
            if self.volumeView.superview == nil { self.keyWindow?.addSubview(self.volumeView) }
            let slider = self.volumeView.subviews.first { $0 is UISlider } as? UISlider
            slider?.value = Float(min(max(value, 0), 1))
          }
          result(nil)
          return
        default:
          break
        }
        guard call.method == "systemProxy" else {
          result(FlutterMethodNotImplemented)
          return
        }
        let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] ?? [:]
        func address(_ prefix: String) -> String {
          guard (settings["\(prefix)Enable"] as? NSNumber)?.boolValue == true,
                let host = settings["\(prefix)Proxy"] as? String,
                let port = settings["\(prefix)Port"] as? NSNumber,
                !host.isEmpty, port.intValue > 0 else { return "" }
          let name = host.contains(":") ? "[\(host)]" : host
          return "http://\(name):\(port.intValue)"
        }
        let http = address("HTTP")
        let https = address("HTTPS")
        result(["http": http, "https": https.isEmpty ? http : https,
                "bypass": settings["ExceptionsList"] as? [String] ?? [],
                "pac": (settings["ProxyAutoConfigEnable"] as? NSNumber)?.boolValue == true])
      }
    }
  }
  private func endDownloadBackgroundTask(generation: Int? = nil) {
    if let generation, generation != backgroundGeneration { return }
    guard backgroundTask != .invalid else { return }
    let task = backgroundTask
    backgroundTask = .invalid
    UIApplication.shared.endBackgroundTask(task)
  }

  private func requestPhotoAccess(_ completion: @escaping (Bool) -> Void) {
    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      DispatchQueue.main.async { completion(status == .authorized || status == .limited) }
    }
  }
}

private final class AirPlayPickerCoordinator: NSObject, AVRoutePickerViewDelegate {
  private let picker: AVRoutePickerView
  private(set) var didBeginPresenting = false
  private var cleanedUp = false
  var onFinish: (() -> Void)?

  init(picker: AVRoutePickerView) {
    self.picker = picker
    super.init()
  }

  func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
    didBeginPresenting = true
  }

  func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
    cleanup()
  }

  func cleanup() {
    guard !cleanedUp else { return }
    cleanedUp = true
    picker.delegate = nil
    picker.removeFromSuperview()
    let finish = onFinish
    onFinish = nil
    finish?()
  }
}

final class MediaControls {
  private let channel: FlutterMethodChannel
  private var targets: [(MPRemoteCommand, Any)] = []
  private var observers: [NSObjectProtocol] = []
  private var artworkPath = ""
  private var artwork: MPMediaItemArtwork?
  private var playing = false
  private var resumeAfterInterruption = false

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "duanju/media", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "update":
        self?.update(call.arguments as? [String: Any] ?? [:])
      case "clear":
        self?.clear()
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      result(nil)
    }
    let center = NotificationCenter.default
    observers.append(center.addObserver(
      forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
    ) { [weak self] note in
      guard let self, !self.targets.isEmpty,
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
      if type == .began {
        self.resumeAfterInterruption = self.playing
        if self.playing { self.send("pause") }
        return
      }
      let options = AVAudioSession.InterruptionOptions(
        rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
      if self.resumeAfterInterruption && options.contains(.shouldResume) { self.send("play") }
      self.resumeAfterInterruption = false
    })
    observers.append(center.addObserver(
      forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
    ) { [weak self] note in
      guard let self, self.playing,
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
            AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
      self.send("pause")
    })
  }

  private func send(_ command: String, positionMs: Double? = nil) {
    var arguments: [String: Any] = ["command": command]
    if let positionMs { arguments["positionMs"] = positionMs }
    channel.invokeMethod("command", arguments: arguments)
  }

  private func bind(_ command: MPRemoteCommand, _ handler: @escaping (MPRemoteCommandEvent) -> Void) {
    let token = command.addTarget { event in
      handler(event)
      return .success
    }
    targets.append((command, token))
  }

  private func update(_ args: [String: Any]) {
    let commands = MPRemoteCommandCenter.shared()
    if targets.isEmpty {
      let session = AVAudioSession.sharedInstance()
      try? session.setCategory(.playback, mode: .moviePlayback)
      try? session.setActive(true)
      bind(commands.playCommand) { [weak self] _ in self?.send("play") }
      bind(commands.pauseCommand) { [weak self] _ in self?.send("pause") }
      bind(commands.togglePlayPauseCommand) { [weak self] _ in self?.send("toggle") }
      bind(commands.nextTrackCommand) { [weak self] _ in self?.send("next") }
      bind(commands.previousTrackCommand) { [weak self] _ in self?.send("previous") }
      bind(commands.changePlaybackPositionCommand) { [weak self] event in
        guard let event = event as? MPChangePlaybackPositionCommandEvent else { return }
        self?.send("seek", positionMs: event.positionTime * 1000)
      }
    }
    playing = args["playing"] as? Bool ?? false
    commands.previousTrackCommand.isEnabled = args["hasPrevious"] as? Bool ?? false
    commands.nextTrackCommand.isEnabled = args["hasNext"] as? Bool ?? false
    let path = args["artwork"] as? String ?? ""
    if path != artworkPath {
      artworkPath = path
      artwork = path.isEmpty ? nil : UIImage(contentsOfFile: path).map { image in
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
      }
    }
    let rate = (args["rate"] as? NSNumber)?.doubleValue ?? 1
    let duration = ((args["durationMs"] as? NSNumber)?.doubleValue ?? 0) / 1000
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: args["title"] as? String ?? "",
      MPMediaItemPropertyArtist: args["subtitle"] as? String ?? "",
      MPNowPlayingInfoPropertyElapsedPlaybackTime: ((args["positionMs"] as? NSNumber)?.doubleValue ?? 0) / 1000,
      MPNowPlayingInfoPropertyPlaybackRate: playing ? rate : 0,
      MPNowPlayingInfoPropertyDefaultPlaybackRate: rate,
      MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
    ]
    if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
    if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
    let center = MPNowPlayingInfoCenter.default()
    center.nowPlayingInfo = info
  }

  private func clear() {
    for (command, token) in targets { command.removeTarget(token) }
    targets.removeAll()
    playing = false
    resumeAfterInterruption = false
    let center = MPNowPlayingInfoCenter.default()
    center.nowPlayingInfo = nil
  }
}
