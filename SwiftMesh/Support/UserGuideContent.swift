//
//  UserGuideContent.swift
//  SwiftMesh
//
//  The in-app manual, written for newcomers to MeshCore — one place to keep
//  it accurate as features change, since a stale manual is worse than no
//  manual. Each body is Markdown, rendered with SwiftUI's native
//  Text(markdown:) (inline bold/italic; list markers show as typed), and the
//  same text becomes the shareable PDF (UserGuidePDF) and
//  docs/SwiftMesh-User-Manual.pdf.
//
//  Write for amateurs: short sentences, numbered steps, exact on-screen
//  names in bold, jargon explained or in the Glossary.
//
//  Localization: every title and body is a String(localized:) entry with a
//  stable key (guide.v2.<section id>.title / .body) and the English text as
//  its default value. The v2 keys replaced the old reference-style guide on
//  2026-11-30; Spanish and French are still to be translated. When you
//  change the English here, update those translations too. Keep the
//  Markdown intact when translating.
//  iOS/iPadOS/macOS only — not surfaced on the Watch.
//

import Foundation

struct UserGuideSection: Identifiable, Sendable {
    let id: String
    let title: String
    let systemImage: String
    let body: String
}

enum UserGuideContent {
    static let sections: [UserGuideSection] = [
        UserGuideSection(
            id: "welcome",
            title: String(localized: "guide.v2.welcome.title", defaultValue: "Welcome: What Is SwiftMesh?", comment: "Title of a section of the in-app User Guide"),
            systemImage: "hand.wave",
            body: String(localized: "guide.v2.welcome.body", defaultValue: """
            SwiftMesh lets your iPhone, iPad or Mac send text messages **without the internet or a phone signal**. It does this by talking to a small **MeshCore radio** that you carry or keep nearby.

            **How it works, in plain words**

            - Your phone connects to your own radio, usually over Bluetooth.
            - Your radio sends your message through the air to other MeshCore radios.
            - Radios called **repeaters** pass messages along, so a message can hop across a town or a valley to reach someone far away.
            - This network of radios is called a **mesh**. Nobody owns it and there's no monthly bill.

            **What you need**

            1. A MeshCore radio running **companion** firmware (the kind meant to pair with a phone).
            2. The radio charged and switched on.
            3. SwiftMesh on your iPhone, iPad or Mac.

            **Good to know**

            - Messages are short: about 160 letters, like an old-style text message.
            - Messages can take a few seconds, or longer, to arrive. That's normal for radio.
            - SwiftMesh keeps your message history on your phone. The radio itself stores almost nothing, so if you delete the app, your history goes with it (see **Settings, Appearance and Backups** to make a backup).

            This guide starts with the basics and gets more detailed as you go. You don't need to read it all at once.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "first-connection",
            title: String(localized: "guide.v2.first-connection.title", defaultValue: "Connecting Your Radio", comment: "Title of a section of the in-app User Guide"),
            systemImage: "antenna.radiowaves.left.and.right",
            body: String(localized: "guide.v2.first-connection.body", defaultValue: """
            You only need to do this once. After that, SwiftMesh reconnects by itself.

            **On iPhone or iPad**

            1. Switch your radio on and keep it within a few feet of your phone.
            2. Open SwiftMesh. Swipe through the welcome pages and tap **Get Started**.
            3. Tap **Scan for Devices**.
            4. When your phone asks to use Bluetooth, tap **Allow**.
            5. Wait a moment. Your radio appears in the list, usually with a name starting with **MeshCore-**. Tap it.
            6. If your phone asks for a pairing code, type the code shown on the radio's screen or in its instructions.

            When it's connected, the strip at the very top of the screen shows your radio's name and battery.

            **On a Mac**

            Do the same from the device list. A Mac can also use a radio plugged in with a **USB cable**: pick its port from the device list.

            **Radios on Wi-Fi**

            Some radios join your Wi-Fi instead of using Bluetooth. Tap your radio's name at the top of the screen, choose **Connect by Wi-Fi**, and type the address and port from the radio's instructions.

            **More than one radio?**

            SwiftMesh talks to one radio at a time. To switch, tap the radio's name at the top of the screen and pick another one. The menu there also has **Scan for Devices** (to add a radio) and **Settings**.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "radio-settings",
            title: String(localized: "guide.v2.radio-settings.title", defaultValue: "Matching Your Area's Radio Settings", comment: "Title of a section of the in-app User Guide"),
            systemImage: "dial.medium",
            body: String(localized: "guide.v2.radio-settings.body", defaultValue: """
            Radios can only hear each other when they all use the **same radio settings**. Think of it like tuning everyone to the same station.

            **The easy way**

            1. Ask your local mesh group which settings they use. Most areas use a standard preset.
            2. Go to the **Device** tab, then **Radio**.
            3. Pick your area from **Region**.
            4. Tap **Save Radio Settings**, check the numbers, and confirm.

            SwiftMesh then reads the settings back from the radio and shows what it actually saved. If something didn't stick, it tells you.

            **If your area uses custom numbers**

            Under **Device → Radio** you can type the frequency, bandwidth, spreading factor and coding rate yourself. Copy them exactly from your local group. One wrong number means you won't hear anyone.

            **Transmit power**

            Leave this at your area's usual setting unless you know you need to change it. Higher power uses more battery and must stay within your country's legal limits.

            **Name your radio**

            Go to **Device → Node**, type a name in **Node name** and tap **Save Name**. This is the name other people see. On public channels it's added to the front of every message you send.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "first-message",
            title: String(localized: "guide.v2.first-message.title", defaultValue: "Sending Your First Message", comment: "Title of a section of the in-app User Guide"),
            systemImage: "paperplane",
            body: String(localized: "guide.v2.first-message.body", defaultValue: """
            **Say hello on the public channel**

            1. Go to the **Chats** tab.
            2. Tap **Public** (most radios come with this channel already set up).
            3. Type a short message in the box at the bottom, such as "Hello from Springfield", and tap send.

            Everyone nearby who's on the same channel can read it.

            **Tell the mesh you exist**

            Other people only see you after your radio announces itself. This is called an **advert**. To send one now, go to **Device → Node** and tap **Send Advertisement Now** (or use the **Advert** button on the Dashboard in the **Diagnostics** tab).

            **Send a private message**

            1. In **Chats**, tap the **New** button (the pencil and paper).
            2. Choose **New Direct Message**.
            3. Pick the person from the list and type your message.

            A person only appears in this list once your radio has heard their advert. If you don't see them, ask them to send one.

            **Did it arrive?** Under each message you send, a small label shows its progress:

            - **Sending**: still going out.
            - **Sent**: your radio sent it.
            - **Recipient acknowledged**: the other person's radio confirmed it arrived (private messages only).
            - **Send failed · Tap to resend**: it didn't get through. Tap to try again.

            Public channel messages can't confirm delivery, because they go to everyone.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "chats",
            title: String(localized: "guide.v2.chats.title", defaultValue: "Using Chats", comment: "Title of a section of the in-app User Guide"),
            systemImage: "bubble.left.and.bubble.right",
            body: String(localized: "guide.v2.chats.body", defaultValue: """
            The **Chats** tab lists all your conversations, newest first: private chats, channels and room servers.

            **Finding a chat**

            - Use the search box at the top to find a name or a word in any message.
            - Tap a filter under the search box to show only **Unread**, **Mentions** (messages that name you), **Favorites**, **Direct**, **Channels** or **Rooms**. Tap **All** to see everything again.
            - **Press and hold** a chat to **Pin** it to the top, **Archive** it out of the way, or change its notifications.

            **Things you can do with a message**

            Press and hold any message to see these:

            - **Reply** inserts the sender’s name. **Quote Reply** adds a short excerpt before your draft. Review the text before sending.
            - **Copy** or **Select Text**: copy all of it, or pick just a part.
            - **Forward**: send it on to another chat, channel or room. You can edit it first.
            - **Details** and **View Path**: when it arrived, how strong the signal was, and which repeaters it came through.
            - **React Locally** and **Bookmark** stay on your device. **Send Reaction** transmits an emoji and a short reference to a received direct or channel message. The whole channel can see a channel reaction. Other apps may show the reference as text.
            - **Resend**: send one of your own messages again.
            - **Delete**: removes it from this device only.

            **Handy extras**

            - **@mentions**: type **@** and start a name to tag someone.
            - **Canned messages**: the button next to the message box offers ready-made replies.
            - **Schedule Send**: send a message later. Your radio must be connected at that time.
            - **Photos** only reach other people using SwiftMesh.
            - **Export** a whole conversation as text or PDF from the chat's menu.

            **Why can't I type more?** The mesh only carries about 160 letters per message. A counter warns you as you get close.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "channels",
            title: String(localized: "guide.v2.channels.title", defaultValue: "Channels: Group Conversations", comment: "Title of a section of the in-app User Guide"),
            systemImage: "number",
            body: String(localized: "guide.v2.channels.body", defaultValue: """
            A **channel** is a group chat that anyone with the channel's name or key can read.

            **Kinds of channel**

            - **Public**: the shared channel almost every radio has. Anyone can read it.
            - **Hashtag channels** (for example #hiking): anyone who types the same name joins. Easy to share, but not private.
            - **Private channels**: only people with the secret key can read them. Share the key with a QR code.

            **Join or create a channel**

            1. In **Chats**, tap **New** (the pencil and paper), then **Manage Channels**.
            2. Tap **Add Channel**.
            3. Choose one:
               - **Join a Hashtag Channel**: type the name.
               - **Create a Private Channel**: SwiftMesh makes a secret key for you.
               - **Scan Channel QR**: point your camera at someone's channel QR code.
               - **Join a Private Channel**: type a key someone gave you.

            **Invite someone to a private channel**

            In **Manage Channels**, press and hold the channel and choose **Show QR Code**. Let the other person scan it with SwiftMesh.

            **A busy channel?**

            - Open the channel and use its menu to change **Notifications** to **Mentions Only** or **Mute**.
            - Press and hold a message to **Ignore** that sender on the channel.
            - Use **Keyword Filters** (see **Staying Safe and Private**) to hide messages containing certain words.

            Channel names at the start of a message, like "Sam: hi", are typed by the sender, so anyone could claim any name.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "contacts",
            title: String(localized: "guide.v2.contacts.title", defaultValue: "Contacts and New Nodes", comment: "Title of a section of the in-app User Guide"),
            systemImage: "person.2",
            body: String(localized: "guide.v2.contacts.body", defaultValue: """
            The **Contacts** tab lists the radios your own radio knows about: people, repeaters, room servers and sensors. This list is **stored on your radio** and SwiftMesh shows a copy of it.

            **How people get added**

            When your radio hears another radio's advert, it can add it to its contacts automatically. You choose how in **Device → Node → Contact Discovery**:

            - **Add Every Node**: everything your radio hears is added.
            - **Add Selected Types Only**: only the kinds you switch on are added, for example people and repeaters but not room servers. Everything else waits in **Pending Approval** at the top of Contacts, where you can tap **Approve** or **Dismiss**.

            Tap **Save Contact Discovery** after making changes.

            **Adding someone yourself**

            Tap **+** in Contacts and choose **Scan or Paste QR / URI**. Someone can show you their QR code from **Device → Node → Share My Contact Card**.

            **Organizing contacts**

            - **Favorites**: open a contact and switch on **Favorite**. Favorites stay at the top and won't be replaced when your radio's list is full.
            - **Groups**: from the **Options** menu (top right), choose **Manage Groups…** to make groups like "Family" or "Club". Then pick a group from **Group** to show only those contacts.
            - **Cards**: under **Options → Layout**, choose **Cards** for a picture grid instead of a list.
            - **Photo or color**: open a contact and use **Appearance** to give it a photo or a color. Only you see this.
            - **Block**: open a contact and switch on **Blocked** to stop seeing their messages.

            **Tidying up**

            - **Find Stale Contacts** (in **Options**) lists radios you haven't heard from in a long time, so you can remove them and make room.
            - **Refresh from Device** (in **Options**) reloads the list from your radio if anything looks out of date.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "map",
            title: String(localized: "guide.v2.map.title", defaultValue: "The Map", comment: "Title of a section of the in-app User Guide"),
            systemImage: "map",
            body: String(localized: "guide.v2.map.body", defaultValue: """
            The **Map** tab shows where radios are, as far as their adverts say.

            **What you're looking at**

            - **Your blue location pin** shows where you are.
            - **Colored pins** are your contacts. Green means a strong signal, orange OK, red weak, and gray unknown.
            - **Gray pins marked "not a contact"** are radios your phone has heard but that aren't in your contacts.
            - A circle with a number means several radios are close together. Tap it to zoom in.
            - Tap a pin to see the radio's name. Tap a contact's pin for its details, distance and direction.

            Only radios that include their location in their adverts can appear on the map.

            **Map Options** (the button at the top right)

            - **Nodes on Map**: **All Nodes**, **Contacts Only** or **Heard Nodes Only**.
            - **Repeaters & Rooms Only**: hide people and show the network itself.
            - **Map Style**: Standard, Satellite or Hybrid.
            - **Show Live Traffic**: draws lines as messages hop across the mesh.
            - **Measure Distance**: tap two spots to see how far apart they are.
            - **Share My Location**: lets your radio send your phone's position to others. **Show My Location** only shows it to you.

            **Seeing more of the mesh** (both off unless you turn them on)

            - **Use MeshCore Map for Paths**: downloads the public list of repeaters from the official MeshCore map, so hops your radio doesn't know can still be placed. Guesses are marked with a "?" and drawn as dashed lines. The list is about 20 MB and updates weekly; nothing is uploaded.
            - **Show Mesh-Wide Traffic**: draws packets that other people's observer radios heard, so you can see paths that don't end at you. Choose where they come from in **Mesh-Wide Traffic Source**: a free public feed, or a broker you have a login for. It only receives; nothing is sent.

            **Maps without internet**

            Before heading somewhere without phone signal:

            1. Move and zoom the map to the area you'll be in.
            2. Open **Map Options** and tap **Download Area for Offline Use…**.
            3. Pick a map source and how much detail you want. SwiftMesh shows how big the download will be.
            4. Tap **Download**.

            The free USGS maps cover the United States only. Downloads are limited in size, so zoom in on the area you need.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "repeaters",
            title: String(localized: "guide.v2.repeaters.title", defaultValue: "Repeaters and Room Servers", comment: "Title of a section of the in-app User Guide"),
            systemImage: "dot.radiowaves.left.and.right",
            body: String(localized: "guide.v2.repeaters.body", defaultValue: """
            **Repeaters** are radios, often on hills, rooftops or towers, that pass messages along so they travel farther. You don't need to do anything for them to help you.

            **Room servers** are like bulletin boards: messages posted there are kept so people who join later can read them. They appear in **Chats** once you log in.

            **Checking a repeater**

            1. Open the repeater in **Contacts** (or tap its pin on the map).
            2. Tap **Open Admin Console**.
            3. Tap **Check Link**. SwiftMesh asks the repeater three times how well it hears you and reports back.

            You can also tap **Request Status** (battery, uptime, noise) and **Request Telemetry** without a password.

            **If you look after a repeater**

            Log in with its admin password to:

            - **Set Clock From This Device**: fixes a repeater whose clock is wrong.
            - Change its radio settings, read its **Access Control List** and use its **CLI Console** (for experienced users).
            - Manage **Regions**: which areas it passes traffic for.
            - See **Neighbours SNR Map**: the radios it can hear, drawn on a map.
            - See **Telemetry History**: charts of its battery and sensors over time.

            Changes you make are read back from the repeater so you can see what it actually saved. Only change settings on repeaters you're responsible for.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "safety",
            title: String(localized: "guide.v2.safety.title", defaultValue: "Staying Safe and Private", comment: "Title of a section of the in-app User Guide"),
            systemImage: "lock.shield",
            body: String(localized: "guide.v2.safety.body", defaultValue: """
            **Who can read my messages?**

            - **Private messages** are encrypted. Only the person you send them to can read them.
            - **Private channels** can be read by anyone who has the channel key.
            - **Public and hashtag channels** can be read by anyone. Don't post anything there you wouldn't say out loud in public.

            **Your location**

            - Your position is only shared if you turn on **Share My Location** on the Map or set a location in **Device → Node**.
            - Turn location sharing off when you don't want people to know where you are.

            **Links in messages**

            Every link is checked on your device for common tricks (fake-looking addresses, link shorteners, downloads of apps). A suspicious link gets a warning under the message and asks before it opens. You can block whole websites in **Settings → Chats → Link Safety**.

            Links aren't opened or previewed automatically unless you turn that on in **Settings → Chats**.

            **Hide unwanted messages**

            **Settings → Chats → Keyword Filters** hides incoming messages containing words you choose. They're kept, not deleted, and you can show them again from the chat's menu. Emergency reports always get through.

            **Is it really them?**

            Anyone can type any name on a channel. To prove a message is really from someone, they can sign it from **Device → Security → Sign With Node Key**, and you can check it with **Verify a Signature…** on the same screen, or **Verify Signature…** on the message itself.

            **Lock the app**

            **Settings → App Security → App Lock** asks for Face ID or Touch ID before SwiftMesh opens. Message text is also hidden from widgets while it's on.

            **Your private key**

            Your radio has a secret key that proves who you are. Never share an exported key. Anyone with it can pretend to be you.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "emergency",
            title: String(localized: "guide.v2.emergency.title", defaultValue: "Emergencies (MECP)", comment: "Title of a section of the in-app User Guide"),
            systemImage: "light.beacon.max.fill",
            body: String(localized: "guide.v2.emergency.body", defaultValue: """
            SwiftMesh understands **MECP**, a simple format for emergency messages that any MeshCore app can read.

            **This is not a replacement for emergency services.** Always call your local emergency number if you can.

            **Sending an emergency report**

            1. Turn on **Show MECP Button in Chat** in **Settings → MECP (Emergency Reports)**.
            2. Open the chat or channel where help can see it.
            3. Tap the emergency button next to the message box.
            4. Choose how serious it is: **MAYDAY** (life in danger), **URGENT**, **SAFETY** or **ROUTINE**.
            5. Add what you need and send it.

            **Receiving one**

            Reports appear in the **Incident** tab. A MAYDAY or URGENT report always alerts you, even if that chat is muted. From the Incident tab you can acknowledge a report and mark it resolved.

            On Apple Watch, the **SOS** page sends a report with your position. Hold the button to send.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "dashboard",
            title: String(localized: "guide.v2.dashboard.title", defaultValue: "Dashboard and Signal Basics", comment: "Title of a section of the in-app User Guide"),
            systemImage: "gauge.with.dots.needle.33percent",
            body: String(localized: "guide.v2.dashboard.body", defaultValue: """
            The **Diagnostics** tab opens on the **Dashboard**, a quick look at how your radio is doing.

            **The cards**

            - **Battery**: shown in millivolts (mV). Around 4,200 mV is full and around 3,300 mV is nearly empty for most radios.
            - **Signal**: how strong the last message heard was.
            - **Radio**: your frequency and settings, how long the radio has been on, and its temperature if it reports one.
            - **GPS**, **Nodes** and **Chats**: tap any card to open more detail.

            The **Mesh Radar** at the top shows radios heard recently around you, by direction and distance.

            **Signal numbers, made simple**

            - **RSSI** is how loud a signal is. Closer to zero is louder: -60 is very strong, -120 is very weak.
            - **SNR** is how clearly it stands out from background noise. Above 5 is good, around 0 is OK, and LoRa radios can still decode signals below 0.
            - **Noise floor** is the background hiss your radio hears. Lower (more negative) is better.

            **Spectrum**

            Tap **Spectrum** to watch the noise floor and signal over time. Choose a **Style** you like, swipe between styles in full screen, and tap the chart for a reading.

            **Tools for curious users**

            **Tools** has **Discover** (find radios near you), **Trace Path** (see the route to a radio), and **Wardrive** (map which repeaters you can reach as you move around).
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "notifications",
            title: String(localized: "guide.v2.notifications.title", defaultValue: "Notifications, Widgets and Apple Watch", comment: "Title of a section of the in-app User Guide"),
            systemImage: "bell.badge",
            body: String(localized: "guide.v2.notifications.body", defaultValue: """
            **Notifications**

            SwiftMesh tells you about new messages, even when it's in the background. You can reply right from the notification.

            - To quiet a chat, open it and set **Notifications** to **Mentions Only** or **Mute**.
            - Turn all message notifications on or off in **Settings → Notifications & Feedback**.
            - If SwiftMesh loses its connection to your radio for a while, it warns you that you might be missing messages.

            **Widgets and Live Activities (iPhone)**

            Add the SwiftMesh widget to your Home Screen to see connection, battery and unread messages, with a button to send an advert. Turn on the Live Activity in **Settings → Widgets & Live Status** to see your radio on the Lock Screen and in the Dynamic Island.

            **Apple Watch**

            The SwiftMesh watch app works through your iPhone. Turn the Digital Crown to move between pages:

            - **Chats**: read and reply with quick replies, dictation or scribble.
            - **Nodes**: tap a radio for a compass that points to it.
            - **Status**: your radio's battery and signal.
            - **SOS**: send an emergency report.

            Siri on the watch: say "Send a SwiftMesh message to" and a channel or contact name. Siri reads the message back before sending.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "automation",
            title: String(localized: "guide.v2.automation.title", defaultValue: "Shortcuts, Siri and Automations", comment: "Title of a section of the in-app User Guide"),
            systemImage: "bolt.badge.clock",
            body: String(localized: "guide.v2.automation.body", defaultValue: """
            SwiftMesh works with Apple's Shortcuts app and Siri, and can act on its own when certain messages arrive.

            **Siri**

            Try "Send a mesh message to" and a contact's name, "Send a mesh channel message to" and a channel, "Read my mesh messages from" and a channel, "Share my location with" and a channel, "Check my mesh status" or "How many unread mesh messages". Add "in SwiftMesh" if Siri isn't sure which app you mean. Before sending, Siri reads your message back and asks.

            **Shortcuts**

            In the Shortcuts app, search for SwiftMesh. You'll find:

            - **Send Mesh Message** and **Send Mesh Channel Message**: each has **Confirm Before Sending**, on by default. Turn it off in a shortcut that runs on its own.
            - **Get Recent Mesh Messages**: the latest messages in a channel or conversation, with the text, sender and time, for the next action to use. Choose **Unread Only** if you want.
            - **Share My Location on the Mesh**, **Connect Mesh Radio**, **Disconnect Mesh Radio** and **Open Mesh Conversation**.
            - **Send Mesh Advertisement**, **Is Mesh Connected**, **Check Mesh Status** and **Analyze Mesh Health**.

            Sending needs your radio connected. If SwiftMesh isn't running, the shortcut asks to open it and waits for the radio.

            **Message Automations**

            Shortcuts can't start when a mesh message arrives, so SwiftMesh does that part. In **Settings → Notifications & Feedback → Message Automations**, make a rule:

            1. **When a message arrives** from a certain node (**Name Is** or **Name Contains**), in a certain conversation, or containing a word.
            2. **Then** **Alert Me** (even if that chat is muted) and/or **Run Shortcut** with the name of a shortcut. The message text is passed to it.

            On a Mac the shortcut runs straight away. On iPhone and iPad it runs at once while SwiftMesh is open; otherwise you get an alert, and tapping it runs the shortcut. On a channel, the name a rule matches is whatever the sender typed, so anyone could use it.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "settings-backup",
            title: String(localized: "guide.v2.settings-backup.title", defaultValue: "Settings, Appearance and Backups", comment: "Title of a section of the in-app User Guide"),
            systemImage: "gear",
            body: String(localized: "guide.v2.settings-backup.body", defaultValue: """
            Open **Settings** from the menu on your radio's name at the top of the screen (iPhone) or the toolbar (iPad and Mac). Type in the search box to find any setting by name.

            **Make it yours**

            - **Appearance**: light or dark, accent color, **Node Colors** (a color for each type of radio) and **Dashboard Background** (a color, gradient or photo behind the Dashboard).

            **Back up your data**

            SwiftMesh keeps your messages on this device. To keep a copy:

            1. Go to **Settings → Data Management**.
            2. Tap **Export App Backup**, enter and confirm a password of at least 12 characters, then save the file. Keep the password separately. SwiftMesh cannot recover it.

            The backup includes your contacts, channels, messages and settings. **It contains your channel keys, so keep it private.** It never contains your radio's identity key or repeater passwords.

            Use **Restore App Backup** on the destination device. Enter the password, review the summary and confirm replacement only if you want to replace local data. Older unencrypted backups still open without a password.

            **Help**

            - This guide is always in **Settings → About → User Guide**. Use **Share as PDF** to save or print it.
            - **Report a Problem** (in **About**) emails the developer with details that help fix it.

            SwiftMesh has no account, no ads and sends no analytics.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "advanced",
            title: String(localized: "guide.v2.advanced.title", defaultValue: "For Advanced Users", comment: "Title of a section of the in-app User Guide"),
            systemImage: "wrench.and.screwdriver",
            body: String(localized: "guide.v2.advanced.body", defaultValue: """
            You don't need any of this to use SwiftMesh. It's here when you're ready.

            - **Mesh Analyzer** (**Settings → Mesh Analysis**): reads your logs and reports on mesh health. With Apple Intelligence you can ask it questions. All analysis happens on your device.
            - **MQTT and Home Assistant**: send your radio's status to a home automation server.
            - **MeshCore MQTT Network**: share the packets your radio hears with a public coverage map. Off unless you turn it on.
            - **TAK Gateway**: pass emergency reports and positions to ATAK or WinTAK.
            - **Node CLI** (**Device → Security**): type commands directly to your radio.
            - **Remote CLI**: let a trusted contact run commands on your radio over the mesh. Only allow this for people you fully trust, because they can change your settings.
            - **Local REST API** (Mac only): control SwiftMesh from your own scripts.
            - **Path settings**: a contact's page lets you set a route by hand or go back to **Flood Routing**.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "troubleshooting",
            title: String(localized: "guide.v2.troubleshooting.title", defaultValue: "Troubleshooting", comment: "Title of a section of the in-app User Guide"),
            systemImage: "questionmark.circle",
            body: String(localized: "guide.v2.troubleshooting.body", defaultValue: """
            **I can't find my radio when scanning.**

            - Make sure it's on, charged and running companion firmware.
            - Keep it close to your phone.
            - Check that SwiftMesh is allowed to use Bluetooth: iPhone **Settings → Privacy & Security → Bluetooth**.
            - If the radio is connected to another phone or app, disconnect it there first.

            **Nobody sees my messages.**

            - Check your radio settings match your area (see **Matching Your Area's Radio Settings**).
            - Send an advert (**Device → Node → Send Advertisement Now**).
            - You may be out of range of other radios or repeaters. Try somewhere higher or more open.

            **My message says "Send failed".**

            Tap it to resend. If it keeps failing, the person may be out of range. Try again later, or use a channel instead.

            **The map is empty.**

            Only radios that share their location appear. Check **Map Options → Nodes on Map** is set to **All Nodes**, and zoom out.

            **My contacts list looks short or out of date.**

            In **Contacts**, open **Options** and tap **Refresh from Device**.

            **Room servers (or other types) keep being added.**

            Go to **Device → Node → Contact Discovery**, choose **Add Selected Types Only**, switch off the types you don't want, and tap **Save Contact Discovery**.

            **I'm not getting notifications.**

            Check **Settings → Notifications & Feedback**, the chat's own notification setting, and that SwiftMesh is allowed to send notifications in your phone's Settings app.

            **Still stuck?** Use **Settings → About → Report a Problem**.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        ),
        UserGuideSection(
            id: "glossary",
            title: String(localized: "guide.v2.glossary.title", defaultValue: "Glossary", comment: "Title of a section of the in-app User Guide"),
            systemImage: "character.book.closed",
            body: String(localized: "guide.v2.glossary.body", defaultValue: """
            - **Advert**: a short "I'm here" message your radio sends so others can find it.
            - **Channel**: a group chat. Public, hashtag or private.
            - **Companion radio**: a MeshCore radio that pairs with your phone. This is yours.
            - **Contact**: a radio your radio knows about.
            - **Firmware**: the software inside the radio.
            - **Flood**: sending a message out in every direction to find its way, instead of along a known route.
            - **Hop**: one jump from one radio to the next. "2 hops" means it went through two repeaters.
            - **LoRa**: the long-range, low-power radio technology MeshCore uses.
            - **MECP**: a simple format for emergency messages.
            - **Mesh**: the network formed by everyone's radios.
            - **mV (millivolts)**: how the radio reports its battery level.
            - **Noise floor**: the background radio noise your radio hears.
            - **Node**: any radio on the mesh.
            - **Repeater**: a radio that passes messages along to extend range.
            - **Room server**: a radio that keeps messages for people to read later, like a bulletin board.
            - **RSSI**: how loud a received signal is.
            - **SNR**: how clearly a signal stands out from noise.
            """, comment: "Body of a section of the in-app User Guide (written for beginners), in Markdown. Keep the Markdown and the on-screen names consistent with the translated app.")
        )
    ]
}
