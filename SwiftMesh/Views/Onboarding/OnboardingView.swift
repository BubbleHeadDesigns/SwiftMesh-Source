//
//  OnboardingView.swift
//  SwiftMesh
//

import SwiftUI

struct OnboardingView: View {
    @Binding var isPresented: Bool
    @State private var page = 0

    private let pages: [(icon: String, title: String, body: String)] = [
        ("antenna.radiowaves.left.and.right", "Welcome to SwiftMesh",
         "A native MeshCore client for iPhone, iPad, and Mac. Connect to your node over Bluetooth or USB to get started."),
        ("bubble.left.and.bubble.right", "Messages & Channels",
         "Send direct messages and join channels. Everything is stored on this device — your node itself keeps no history."),
        ("bell.badge", "Notifications",
         "SwiftMesh can notify you of new messages, with a quick-reply action right from the notification — including on a paired Apple Watch."),
        ("lock.shield", "Your Data, Your Device",
         "No analytics, no account, no cloud sync. Optionally lock the app with Face ID or Touch ID in Settings."),
        ("book", "Need a Hand?",
         "A full user guide covering chats, the map, repeater admin, and more is always available in Settings → About → User Guide."),
    ]

    var body: some View {
        VStack(spacing: 24) {
            TabView(selection: $page) {
                ForEach(Array(pages.enumerated()), id: \.offset) { index, item in
                    VStack(spacing: 16) {
                        // The welcome page shows the mesh itself; the rest
                        // keep their symbol, with a gentle bounce on arrival.
                        if index == 0 {
                            MeshIllustration(size: 150)
                        } else {
                            Image(systemName: item.icon).font(.system(size: 56)).foregroundStyle(.tint)
                                .symbolEffect(.bounce, value: page == index)
                                .accessibilityHidden(true)
                        }
                        Text(item.title).font(.title2.bold())
                        Text(item.body).multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal)
                    }
                    .tag(index)
                    .padding()
                }
            }
            #if os(iOS)
            .tabViewStyle(.page)
            #endif

            Button(page == pages.count - 1 ? "Get Started" : "Next") {
                if page == pages.count - 1 {
                    UserDefaults.standard.set(true, forKey: "didCompleteOnboarding")
                    isPresented = false
                } else {
                    page += 1
                }
            }
            .buttonStyle(.borderedProminent)
            .padding(.bottom)
        }
        .interactiveDismissDisabled()
    }
}
