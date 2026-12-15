//
//  PolarEcgRecorderApp.swift
//  PolarEcgRecorder
//
//  Created by Marek Janosik on 27.06.2026.
//

import SwiftUI
import UserNotifications

class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey : Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        setupNotificationCategories()
        
        return true
    }

    func setupNotificationCategories() {
        let markEventAction = UNNotificationAction(
            identifier: "MARK_EVENT",
            title: AppLocalization.current.text("Mark Event ⚠️"),
            options: []
        )
        let category = UNNotificationCategory(
            identifier: "ECG_RECORDING",
            actions: [markEventAction],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == "MARK_EVENT" {
            // Trigger the event in PolarManager
            DispatchQueue.main.async {
                PolarManager.shared.markEvent()
                completionHandler()
            }
        } else {
            completionHandler()
        }
    }
}

@main
struct PolarEcgRecorderApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @AppStorage("preventSleep") private var preventSleep: Bool = false
    @AppStorage("preventLandscapeSleep") private var preventLandscapeSleep = false
    @State private var landscapeLive = false
    @AppStorage("appLanguage") private var language = "system"
    @AppStorage("appTheme") private var theme = "system"
    @Environment(\.scenePhase) var scenePhase
    @ObservedObject private var prompts = EventPrompts.shared
    @ObservedObject private var storage = StorageMonitoring.shared

    private var keepAwake: Bool {
        scenePhase == .active && (preventSleep || (preventLandscapeSleep && landscapeLive && prompts.displayed == nil))
    }

    var body: some Scene {
        WindowGroup {
            DashboardView()
                .safeAreaInset(edge: .top, spacing: 0) {
                    if storage.lowSpace || storage.issue != nil {
                        Label(storage.issue ?? AppLocalization.current.text("Low storage. Save your data and free space on the phone."),
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.medium))
                            .padding(8).frame(maxWidth: .infinity)
                            .background(.orange.opacity(0.18))
                    }
                }
                .sheet(item: $prompts.displayed, onDismiss: prompts.next) { mark in
                    PrivateContent { SymptomNoteEditor(mark: mark, isPrompt: true) }
                }
                .environment(\.appLocalization, AppLocalization(language: language))
                .environment(\.locale, AppLocalization(language: language).locale)
                .preferredColorScheme((AppTheme(rawValue: theme) ?? .system).colorScheme)
                .onChange(of: language) { _, _ in
                    delegate.setupNotificationCategories()
                    PolarManager.shared.refreshPresentationPreferences()
                }
                .onAppear {
                    storage.check(prepare: true)
                    prompts.setActive(scenePhase == .active)
                }
                .onPreferenceChange(LandscapeLiveKey.self) { landscapeLive = $0 }
                .onChange(of: keepAwake, initial: true) { _, newValue in
                    UIApplication.shared.isIdleTimerDisabled = newValue
                }
                .onChange(of: scenePhase) { _, newPhase in
                    prompts.setActive(newPhase == .active)
                    switch newPhase {
                    case .background:
                        PolarManager.shared.pauseUIUpdates()
                    case .active:
                        PolarManager.shared.resumeUIUpdates()
                        PolarManager.shared.resumeRecordingPresentation()
                        storage.check()
                    default:
                        break
                    }
                }
        }
    }
}
