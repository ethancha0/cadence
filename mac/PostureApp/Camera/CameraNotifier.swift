import UserNotifications
import os

protocol CameraNotifying {
    func notifyNoCamera()
}

final class CameraNotifier: NSObject, CameraNotifying, UNUserNotificationCenterDelegate {
    private var center: UNUserNotificationCenter { .current() }

    func activate() { center.delegate = self }

    func notifyNoCamera() {
        Task {
            do {
                // macOS asks for permission the first time only.
                guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                    Log.camera.notice("no camera, but notifications are off")
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = "No camera found"
                content.body = "Your walk timer is still running. Open-mouth checks need an open lid or a webcam."
                // One identifier, so a new notice replaces the old one.
                try await center.add(UNNotificationRequest(identifier: "no-camera", content: content, trigger: nil))
                Log.camera.info("no-camera notice sent")
            } catch {
                Log.camera.error("no-camera notice failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
