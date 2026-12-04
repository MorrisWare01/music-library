import Cocoa
import FlutterMacOS
import MediaPlayer
import UserNotifications

final class PlaybackBridge: NSObject, UNUserNotificationCenterDelegate {
  static let shared = PlaybackBridge()

  private let notificationId = "playback"
  private var channel: FlutterMethodChannel?
  private var activity: NSObjectProtocol?
  private var commandsInstalled = false
  private var notificationsGranted = false
  private(set) var active = false
  private(set) var keepAlive = false

  func register(messenger: FlutterBinaryMessenger) {
    if channel != nil {
      return
    }
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    center.setNotificationCategories([
      UNNotificationCategory(
        identifier: notificationId,
        actions: [
          UNNotificationAction(identifier: "previous", title: "上一首", options: []),
          UNNotificationAction(identifier: "toggle", title: "播放/暂停", options: []),
          UNNotificationAction(identifier: "next", title: "下一首", options: []),
        ],
        intentIdentifiers: [],
        options: []
      ),
    ])
    installCommands()
    let channel = FlutterMethodChannel(name: "app.music/session", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
  }

  func reveal() {
    let present = {
      if #available(macOS 14.0, *) {
        NSApp.activate()
      } else {
        NSApp.activate(ignoringOtherApps: true)
      }
      for window in NSApp.windows where window is MainFlutterWindow {
        window.makeKeyAndOrderFront(nil)
      }
    }
    if Thread.isMainThread {
      present()
    } else {
      DispatchQueue.main.async(execute: present)
    }
  }

  func shutdown() {
    clearState()
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "requestPermission":
      requestPermission(result: result)
    case "publish":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "bad_args", message: "publish", details: nil))
        return
      }
      publish(args)
      result(nil)
    case "clear":
      clearState()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func requestPermission(result: @escaping FlutterResult) {
    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { settings in
      switch settings.authorizationStatus {
      case .authorized, .provisional:
        DispatchQueue.main.async {
          self.notificationsGranted = true
          result(true)
        }
      case .denied:
        DispatchQueue.main.async {
          self.notificationsGranted = false
          result(false)
        }
      case .notDetermined:
        center.requestAuthorization(options: [.alert]) { granted, _ in
          DispatchQueue.main.async {
            self.notificationsGranted = granted
            result(granted)
          }
        }
      @unknown default:
        DispatchQueue.main.async {
          self.notificationsGranted = false
          result(false)
        }
      }
    }
  }

  private func publish(_ args: [String: Any]) {
    guard
      let title = args["title"] as? String,
      let status = args["status"] as? String,
      let playing = boolArg(args["playing"]),
      let loading = boolArg(args["loading"]),
      let alive = boolArg(args["keepAlive"]),
      let positionMs = intArg(args["positionMs"])
    else {
      return
    }
    let durationMs = intArg(args["durationMs"])
    active = true
    keepAlive = alive
    setActivity(alive)
    setCommandsEnabled(true)

    var info: [String: Any] = [
      MPMediaItemPropertyTitle: title,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(max(positionMs, 0)) / 1000,
      MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
    ]
    if let durationMs, durationMs > 0 {
      info[MPMediaItemPropertyPlaybackDuration] = Double(durationMs) / 1000
    }
    let center = MPNowPlayingInfoCenter.default()
    center.nowPlayingInfo = info
    center.playbackState = (playing || loading) ? .playing : .paused

    guard notificationsGranted else {
      return
    }
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = status
    content.categoryIdentifier = notificationId
    content.threadIdentifier = notificationId
    content.interruptionLevel = .passive
    let request = UNNotificationRequest(identifier: notificationId, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request)
  }

  private func clearState() {
    active = false
    keepAlive = false
    setActivity(false)
    setCommandsEnabled(false)
    let center = MPNowPlayingInfoCenter.default()
    center.nowPlayingInfo = nil
    center.playbackState = .stopped
    let notifications = UNUserNotificationCenter.current()
    notifications.removeDeliveredNotifications(withIdentifiers: [notificationId])
    notifications.removePendingNotificationRequests(withIdentifiers: [notificationId])
  }

  private func installCommands() {
    if commandsInstalled {
      return
    }
    commandsInstalled = true
    let center = MPRemoteCommandCenter.shared()
    center.playCommand.addTarget { [weak self] _ in
      self?.emit("play")
      return .success
    }
    center.pauseCommand.addTarget { [weak self] _ in
      self?.emit("pause")
      return .success
    }
    center.togglePlayPauseCommand.addTarget { [weak self] _ in
      self?.emit("toggle")
      return .success
    }
    center.nextTrackCommand.addTarget { [weak self] _ in
      self?.emit("next")
      return .success
    }
    center.previousTrackCommand.addTarget { [weak self] _ in
      self?.emit("previous")
      return .success
    }
    center.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let event = event as? MPChangePlaybackPositionCommandEvent else {
        return .commandFailed
      }
      let ms = Int((event.positionTime * 1000).rounded())
      self?.emit("seek", positionMs: max(ms, 0))
      return .success
    }
    setCommandsEnabled(false)
  }

  private func setCommandsEnabled(_ enabled: Bool) {
    let center = MPRemoteCommandCenter.shared()
    center.playCommand.isEnabled = enabled
    center.pauseCommand.isEnabled = enabled
    center.togglePlayPauseCommand.isEnabled = enabled
    center.nextTrackCommand.isEnabled = enabled
    center.previousTrackCommand.isEnabled = enabled
    center.changePlaybackPositionCommand.isEnabled = enabled
  }

  private func setActivity(_ enabled: Bool) {
    if enabled {
      if activity != nil {
        return
      }
      activity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .automaticTerminationDisabled, .suddenTerminationDisabled],
        reason: "正在播放"
      )
      return
    }
    if let activity {
      ProcessInfo.processInfo.endActivity(activity)
      self.activity = nil
    }
  }

  private func emit(_ kind: String, positionMs: Int? = nil) {
    let send = {
      var args: [String: Any] = ["kind": kind]
      if let positionMs {
        args["positionMs"] = positionMs
      }
      self.channel?.invokeMethod("command", arguments: args)
    }
    if Thread.isMainThread {
      send()
    } else {
      DispatchQueue.main.async(execute: send)
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let action = response.actionIdentifier
    if action == UNNotificationDefaultActionIdentifier {
      reveal()
    } else if action != UNNotificationDismissActionIdentifier {
      emit(action)
    }
    completionHandler()
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.list])
  }
}

private func boolArg(_ value: Any?) -> Bool? {
  if let value = value as? Bool {
    return value
  }
  if let value = value as? NSNumber {
    return value.boolValue
  }
  return nil
}

private func intArg(_ value: Any?) -> Int? {
  if let value = value as? Int {
    return value
  }
  if let value = value as? NSNumber {
    return value.intValue
  }
  return nil
}
