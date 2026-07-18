import SwiftUI

struct ChatView: View {
  @ObservedObject var chatVM: ChatViewModel
  @ObservedObject var gameVM: GameViewModel
  @FocusState private var isInputFocused: Bool
  @State private var messageToReport: Message?

  private var emptyHint: String {
    switch chatVM.selectedChannel {
    case .everyone: return "Say hi to the whole group."
    case .seekers: return "Coordinate with fellow seekers."
    case .hiders: return "Plot with your fellow hiders."
    }
  }

  private var chatNotice: (text: String, icon: String, color: Color)? {
    if !gameVM.allowsPersonalizedCommunication {
      return (
        "Chat is unavailable because this Game Center account does not allow personalized communication.",
        "exclamationmark.bubble.fill",
        .orange
      )
    }
    if gameVM.connectionState != .connected {
      let queued = gameVM.queuedReliableMessageCount
      let suffix =
        queued > 0
        ? " \(queued) queued update\(queued == 1 ? "" : "s") will send automatically."
        : " Messages you send are queued on this device and will send automatically."
      return ("Connection interrupted." + suffix, "icloud.slash.fill", .orange)
    }
    if gameVM.queuedReliableMessageCount > 0 {
      let count = gameVM.queuedReliableMessageCount
      return (
        "Sending \(count) queued update\(count == 1 ? "" : "s")…",
        "arrow.up.icloud.fill",
        .blue
      )
    }
    return nil
  }

  var body: some View {
    VStack(spacing: 0) {
      // Channel picker
      HStack(spacing: 0) {
        ForEach(chatVM.visibleChannels) { channel in
          Button {
            withAnimation(.spring(response: 0.3)) {
              chatVM.selectedChannel = channel
            }
          } label: {
            VStack(spacing: 4) {
              HStack(spacing: 4) {
                Image(systemName: channel.systemName)
                  .font(.system(size: 12))
                Text(channel.rawValue)
                  .font(.system(size: 13, weight: .semibold, design: .rounded))
              }
              .foregroundStyle(chatVM.selectedChannel == channel ? .primary : .secondary)
              .padding(.vertical, 8)

              Rectangle()
                .fill(chatVM.selectedChannel == channel ? .blue : .clear)
                .frame(height: 2)
            }
          }
          .frame(maxWidth: .infinity)
          .accessibilityAddTraits(chatVM.selectedChannel == channel ? .isSelected : [])
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 4)
      .glassEffect(.regular, in: .rect(cornerRadius: 0))

      if let notice = chatNotice {
        Label(notice.text, systemImage: notice.icon)
          .font(.system(.caption, design: .rounded, weight: .medium))
          .foregroundStyle(notice.color)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16)
          .padding(.vertical, 8)
          .background(notice.color.opacity(0.1))
          .accessibilityLabel(notice.text)
      }

      if let notice = chatVM.moderationNotice {
        HStack(spacing: 8) {
          Label(notice, systemImage: "hand.raised.fill")
            .font(.system(.caption, design: .rounded, weight: .medium))
          Spacer()
          Button {
            chatVM.moderationNotice = nil
          } label: {
            Image(systemName: "xmark.circle.fill")
          }
          .accessibilityLabel("Dismiss safety notice")
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.1))
      }

      ScrollViewReader { proxy in
        ScrollView {
          if chatVM.filteredMessages.isEmpty {
            VStack(spacing: 12) {
              Image(systemName: chatVM.selectedChannel.systemName)
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
                .padding(.top, 80)
              Text("No messages yet")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
              Text(emptyHint)
                .font(.system(size: 13, design: .rounded))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            }
            .frame(maxWidth: .infinity)
          } else {
            LazyVStack(spacing: 12) {
              ForEach(chatVM.filteredMessages) { message in
                ChatMessageRow(
                  message: message,
                  isCurrentUser: message.senderId == chatVM.currentPlayerId,
                  player: gameVM.player(for: message.senderId),
                  gameVM: gameVM,
                  onBlock: { chatVM.blockPlayer(message.senderId) },
                  onReport: { messageToReport = message }
                )
                .id(message.id)
              }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
          }
        }
        .onChange(of: chatVM.filteredMessages.count) { _, _ in
          if let last = chatVM.filteredMessages.last {
            withAnimation {
              proxy.scrollTo(last.id, anchor: .bottom)
            }
          }
        }
      }

      // Input bar
      VStack(alignment: .trailing, spacing: 4) {
        HStack(spacing: 12) {
          TextField("Message", text: $chatVM.draftText, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...4)
            .submitLabel(.send)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18))
            .focused($isInputFocused)
            .disabled(!gameVM.allowsPersonalizedCommunication)
            .onSubmit(chatVM.sendMessage)
            .onChange(of: chatVM.draftText) { _, newValue in
              if newValue.count > Message.maximumLength {
                chatVM.draftText = String(newValue.prefix(Message.maximumLength))
              }
            }

          Button {
            chatVM.sendMessage()
          } label: {
            Image(systemName: "arrow.up.circle.fill")
              .font(.system(size: 32))
              .foregroundStyle(.blue)
          }
          .disabled(
            !gameVM.allowsPersonalizedCommunication
              || chatVM.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          )
          .accessibilityLabel("Send message")
        }

        if chatVM.draftText.count >= 450 {
          Text("\(chatVM.draftText.count) / \(Message.maximumLength)")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(chatVM.draftText.count == Message.maximumLength ? .orange : .secondary)
            .accessibilityLabel(
              "\(Message.maximumLength - chatVM.draftText.count) characters remaining")
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
      .glassEffect(.regular, in: .rect(cornerRadius: 0))
    }
    .background(Color(.systemGroupedBackground))
    .alert(item: $messageToReport) { message in
      Alert(
        title: Text("Report this player?"),
        message: Text(
          "Their messages will be hidden on this device, and the current game host will receive a safety report about \(message.senderName)."
        ),
        primaryButton: .destructive(Text("Report & Block")) {
          chatVM.blockPlayer(message.senderId)
          gameVM.reportPlayer(
            message.senderId,
            messageId: message.id,
            excerpt: message.text
          )
        },
        secondaryButton: .cancel()
      )
    }
  }
}

private struct ChatMessageRow: View {
  let message: Message
  let isCurrentUser: Bool
  let player: Player?
  let gameVM: GameViewModel
  let onBlock: () -> Void
  let onReport: () -> Void

  var body: some View {
    ChatBubbleView(
      message: message,
      isCurrentUser: isCurrentUser,
      player: player,
      gameVM: gameVM
    )
    .contextMenu {
      if !isCurrentUser {
        Button(action: onBlock) {
          Label("Block Player", systemImage: "person.crop.circle.badge.xmark")
        }
        Button(role: .destructive, action: onReport) {
          Label("Report & Block", systemImage: "exclamationmark.bubble.fill")
        }
      }
    }
  }
}

struct ChatBubbleView: View {
  let message: Message
  let isCurrentUser: Bool
  let player: Player?
  let gameVM: GameViewModel

  private static let timeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.timeStyle = .short
    return formatter
  }()

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      if isCurrentUser {
        Spacer(minLength: 60)
      }

      if !isCurrentUser {
        if let player = player {
          let isTarget = gameVM.isTarget(player)
          PlayerBubbleView(
            player: player,
            isTarget: isTarget,
            proximityTint: isTarget ? gameVM.proximityColor(for: player.id) : nil,
            proximityIntensity: isTarget ? gameVM.proximityIntensity(for: player.id) * 0.6 : 0,
            size: 36,
            showName: false
          )
          .frame(width: 44, height: 44)
          .accessibilityHidden(true)
        }
      }

      VStack(alignment: isCurrentUser ? .trailing : .leading, spacing: 4) {
        if !isCurrentUser {
          Text(message.senderName)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
        }

        Text(message.text)
          .font(.system(size: 15, design: .rounded))
          .padding(.horizontal, 14)
          .padding(.vertical, 8)
          .foregroundStyle(isCurrentUser ? .white : .primary)
          .background(isCurrentUser ? AnyShapeStyle(.blue) : AnyShapeStyle(.clear))
          .glassEffect(
            isCurrentUser ? .regular.tint(.blue) : .regular,
            in: RoundedRectangle(cornerRadius: 18)
          )

        Text(Self.timeFormatter.string(from: message.timestamp))
          .font(.system(size: 10))
          .foregroundStyle(.tertiary)
      }

      if !isCurrentUser {
        Spacer(minLength: 60)
      }
    }
  }
}
