import Combine
import Foundation

/// Presentation state for the bounded, host-validated chat log.
///
/// This model never consumes raw network traffic. GameViewModel authenticates
/// the transport sender, channel membership, and message contents before an
/// event reaches this type.
@MainActor
final class ChatViewModel: ObservableObject {
    @Published var messages: [Message]
    @Published var draftText = ""
    @Published var selectedChannel: ChatChannel = .everyone
    @Published private(set) var isChatAvailable = true
    @Published private(set) var blockedPlayerIDs: Set<UUID>
    @Published var moderationNotice: String?

    private static let maximumMessages = 200
    private static let blockedPlayersKey = "com.hideandseek.blockedPlayers"
    private let hapticsService = HapticsService.shared
    private let soundService = SoundService.shared
    private var cancellables = Set<AnyCancellable>()
    private var onOutgoingMessage: ((Message) -> Void)?

    var currentPlayerId = UUID()
    var currentPlayerName = ""
    var currentPlayerRole: PlayerRole = .hider {
        didSet {
            if !visibleChannels.contains(selectedChannel) { selectedChannel = .everyone }
            // A restored log may have been written while this player had a
            // different role. Never retain the prior team's private history.
            messages.removeAll { !visibleChannels.contains($0.channel) }
        }
    }

    init(initialMessages: [Message] = []) {
        let stored = UserDefaults.standard.stringArray(forKey: Self.blockedPlayersKey) ?? []
        let blocked = Set(stored.compactMap(UUID.init(uuidString:)))
        self.blockedPlayerIDs = blocked
        // Sequence zero is an optimistic local send. Keep it through relaunch:
        // GameViewModel requeues the same UUID, and the host's deduplication
        // makes retry safe whether the original packet arrived or not.
        self.messages = Self.normalized(initialMessages.filter {
            !blocked.contains($0.senderId)
        })
    }

    func bind(to gameViewModel: GameViewModel) {
        cancellables.removeAll()
        gameViewModel.restoreChatHistory(messages)
        onOutgoingMessage = { [weak gameViewModel] message in
            gameViewModel?.sendChat(message)
        }

        gameViewModel.$currentPlayer
            .sink { [weak self] player in
                self?.currentPlayerId = player.id
                self?.currentPlayerName = player.name
                self?.currentPlayerRole = player.role
            }
            .store(in: &cancellables)

        gameViewModel.$allowsPersonalizedCommunication
            .removeDuplicates()
            .sink { [weak self] allowed in
                guard let self else { return }
                self.isChatAvailable = allowed
                if !allowed {
                    self.draftText = ""
                    self.messages.removeAll()
                }
            }
            .store(in: &cancellables)

        gameViewModel.validatedChat
            .sink { [weak self] in self?.receiveMessage($0) }
            .store(in: &cancellables)

        gameViewModel.validatedChatHistory
            .sink { [weak self] in self?.mergeHistory($0) }
            .store(in: &cancellables)
    }

    var visibleChannels: [ChatChannel] {
        switch currentPlayerRole {
        case .seeker: return [.everyone, .seekers]
        case .hider: return [.everyone, .hiders]
        }
    }

    var filteredMessages: [Message] {
        messages.filter {
            $0.channel == selectedChannel && !blockedPlayerIDs.contains($0.senderId)
        }
    }

    func restore(messages restored: [Message]) {
        guard isChatAvailable else { return }
        messages = Self.normalized(restored.filter { !blockedPlayerIDs.contains($0.senderId) })
    }

    func sendMessage() {
        guard isChatAvailable else { return }
        let text = Message.sanitizedText(draftText)
        guard !text.isEmpty, visibleChannels.contains(selectedChannel) else { return }
        guard !Message.containsObjectionableContent(text) else {
            moderationNotice = "That message may contain abusive language and wasn’t sent."
            return
        }
        let message = Message(
            senderId: currentPlayerId,
            senderName: currentPlayerName,
            channel: selectedChannel,
            text: text
        )
        upsert(message)
        draftText = ""
        moderationNotice = nil
        hapticsService.pingTap()
        onOutgoingMessage?(message)
    }

    private func receiveMessage(_ message: Message) {
        guard isChatAvailable, visibleChannels.contains(message.channel),
              !blockedPlayerIDs.contains(message.senderId) else { return }
        let wasPresent = messages.contains { $0.id == message.id }
        upsert(message)
        if !wasPresent, message.senderId != currentPlayerId {
            soundService.playMessagePing()
            hapticsService.messageReceived()
        }
    }

    private func mergeHistory(_ history: [Message]) {
        guard isChatAvailable else { return }
        messages = Self.normalized(messages + history.filter {
            visibleChannels.contains($0.channel) && !blockedPlayerIDs.contains($0.senderId)
        })
    }

    func blockPlayer(_ playerId: UUID) {
        guard playerId != currentPlayerId else { return }
        blockedPlayerIDs.insert(playerId)
        messages.removeAll { $0.senderId == playerId }
        persistBlockedPlayers()
        moderationNotice = "Player blocked. Their chat is hidden on this device."
    }

    func unblockPlayer(_ playerId: UUID) {
        blockedPlayerIDs.remove(playerId)
        persistBlockedPlayers()
        moderationNotice = "Player unblocked."
    }

    func isBlocked(_ playerId: UUID) -> Bool {
        blockedPlayerIDs.contains(playerId)
    }

    private func persistBlockedPlayers() {
        UserDefaults.standard.set(
            blockedPlayerIDs.map(\.uuidString).sorted(),
            forKey: Self.blockedPlayersKey
        )
    }

    private func upsert(_ message: Message) {
        if let index = messages.firstIndex(where: { $0.id == message.id }) {
            // Replace the optimistic local copy with the host timestamp/sequence.
            messages[index] = message
        } else {
            messages.append(message)
        }
        messages = Self.normalized(messages)
    }

    private static func normalized(_ input: [Message]) -> [Message] {
        var byId: [UUID: Message] = [:]
        for message in input {
            if let existing = byId[message.id], existing.sequence > message.sequence { continue }
            byId[message.id] = message
        }
        return byId.values.sorted { lhs, rhs in
            if lhs.sequence > 0, rhs.sequence > 0, lhs.sequence != rhs.sequence {
                return lhs.sequence < rhs.sequence
            }
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
            return lhs.id.uuidString < rhs.id.uuidString
        }.suffix(maximumMessages).map { $0 }
    }
}
