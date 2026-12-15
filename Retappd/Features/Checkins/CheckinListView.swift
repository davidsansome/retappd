import SwiftUI

/// Shared infinite list used by the Feed and Profile tabs. Rows open `CheckinDetailView`.
struct CheckinList<Header: View>: View {
    let model: CheckinListModel
    var showUser = true
    var showActions = false
    /// Whether to declare where checkins, venues and people open. Only the list at the root of a
    /// navigation stack should, as SwiftUI ignores (and warns about) repeats further up the stack.
    var registersDestinations = true
    var emptyText = "No checkins yet."
    /// When set, shows this title in the inline navigation bar once scrolled past the header.
    var scrollTitle: String? = nil
    /// Custom pull-to-refresh action when the caller also reloads sibling state (e.g. profile stats).
    /// Defaults to `model.refresh()`.
    var onRefresh: (() async -> Void)? = nil
    @ViewBuilder var header: () -> Header
    @State private var checkInBeer: BeerLite?
    @State private var editing: Checkin?
    @State private var deleting: Checkin?
    /// Tags this list's links, so its rows only show as selected for checkins it opened itself.
    @State private var listID = UUID()
    @State private var containerWidth: CGFloat = 0
    @State private var connectivity = Connectivity.shared
    @State private var isVisible = false
    @State private var lastActionErrorTitle = "Something went wrong"
    @Environment(DiscoverModel.self) private var discover
    @Environment(AuthStore.self) private var auth

    private var isTwoColumn: Bool { containerWidth >= .twoColumnThreshold }
    private var visibleTopRefreshError: String? {
        guard !model.items.isEmpty, let error = model.error else { return nil }
        // While offline mode is on (or while clearing/refreshing just after turning it off),
        // the persistent bottom offline banner already explains why requests are paused.
        if model.errorIsOffline && (connectivity.offlineMode || model.isRefreshing) { return nil }
        return error
    }

    var body: some View {
        ScrollViewReader { proxy in
            list
                .onChange(of: model.scrollToTopRequests) { scrollToTop(proxy) }
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                header().id(Self.topID)
                if let error = visibleTopRefreshError {
                    TaproomRefreshErrorBanner(
                        message: error,
                        onRetry: { Task { await model.refresh() } },
                        onDismiss: { model.dismissError() }
                    )
                }
                if isTwoColumn {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 14, alignment: .top),
                            GridItem(.flexible(), spacing: 14, alignment: .top),
                        ],
                        alignment: .leading,
                        spacing: 14
                    ) {
                        rows
                    }
                } else {
                    rows
                }
                footer
            }
            .padding(.horizontal, Taproom.margin)
            .padding(.bottom, 16)
            .frame(maxWidth: isTwoColumn ? .wideContentWidth : .readableContentWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
        .modifier(OptionalScrollTitle(title: scrollTitle))
        .foregroundStyle(Taproom.ink)
        .background(Taproom.background)
        .refreshable {
            if let onRefresh {
                await onRefresh()
            } else {
                await model.refresh()
            }
        }
        .task { await model.loadIfNeeded() }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
        .onChange(of: connectivity.offlineMode) { wasOffline, isOffline in
            if wasOffline && !isOffline {
                let clearedOffline = model.dismissOfflineErrors()
                if isVisible {
                    Task { await model.refresh() }
                } else if model.items.isEmpty || clearedOffline || model.error != nil || model.moreError != nil {
                    model.invalidate()
                }
            }
        }
        .onChange(of: model.actionError) { _, err in
            if let title = err?.title { lastActionErrorTitle = title }
        }
        .alert(
            lastActionErrorTitle,
            isPresented: Binding(
                get: { model.actionError != nil },
                set: { if !$0 { model.dismissActionError() } }
            ),
            presenting: model.actionError
        ) { err in
            if err.isOffline {
                Button("Go online") { connectivity.offlineMode = false }
                Button("OK", role: .cancel) {}
            } else {
                Button("OK") {}
            }
        } message: { Text($0.message) }
        .modifier(CheckinDestinations(enabled: registersDestinations, me: model.me))
        .checkInPresentation(item: $checkInBeer) { CheckInSheet(beer: $0, venue: discover.here.first) }
        .checkInPresentation(item: $editing) { CheckInSheet(editing: $0) }
    }

    @ViewBuilder private var rows: some View {
        ForEach(model.items) { c in
            let mine = c.isBy(username: auth.username)
            NavigationLink(value: CheckinRoute(checkin: c, listID: listID)) {
                CheckinRow(checkin: c, showUser: showUser, showHad: !mine,
                           menu: CheckinMenuItems.hasItems(c, isMine: mine) ? { menuItems(c, isMine: mine) } : nil,
                           toast: showActions ? { toggleToast(c) } : nil,
                           confirmingDelete: isConfirmingDelete(c),
                           delete: { Task { await model.delete(c) } })
            }
            .buttonStyle(CardLinkStyle())
            .id(c.id)
            .onAppear { model.onAppear(c) }
            .contextMenu { menuItems(c, isMine: mine) }
        }
    }

    private func menuItems(_ c: Checkin, isMine: Bool) -> CheckinMenuItems {
        CheckinMenuItems(checkin: c, isMine: isMine,
                         checkIn: { checkInBeer = $0 },
                         edit: { editing = c },
                         delete: { deleting = c })
    }

    private func toggleToast(_ c: Checkin) {
        Task { await model.toggleToast(c) }
    }

    private func isConfirmingDelete(_ c: Checkin) -> Binding<Bool> {
        Binding(get: { deleting?.id == c.id }, set: { if !$0, deleting?.id == c.id { deleting = nil } })
    }

    private static var topID: String { "CheckinList.top" }

    private func scrollToTop(_ proxy: ScrollViewProxy) {
        // An empty header has nothing to scroll to, so go to the first row instead.
        if Header.self != EmptyView.self {
            proxy.scrollTo(Self.topID, anchor: .top)
        } else if let first = model.items.first {
            proxy.scrollTo(first.id, anchor: .top)
        }
    }

    @ViewBuilder private var footer: some View {
        if model.items.isEmpty {
            if model.isRefreshing {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
            } else if let e = model.error {
                if model.errorIsOffline && connectivity.offlineMode {
                    ErrorRow(message: e, actionTitle: "Go online") { connectivity.offlineMode = false }
                } else {
                    ErrorRow(message: e) { Task { await model.refresh() } }
                }
            } else {
                Text(emptyText).foregroundStyle(Taproom.muted).frame(maxWidth: .infinity).padding(.vertical, 24)
            }
        } else if model.isLoadingMore {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12)
        } else if let e = model.moreError {
            if model.moreErrorIsOffline && connectivity.offlineMode {
                ErrorRow(message: e, actionTitle: "Go online") { connectivity.offlineMode = false }
            } else {
                ErrorRow(message: e) { Task { await model.loadMore() } }
            }
        }
    }
}

extension CheckinList where Header == EmptyView {
    init(model: CheckinListModel, showUser: Bool = true, showActions: Bool = false,
         registersDestinations: Bool = true, emptyText: String = "No checkins yet.",
         scrollTitle: String? = nil, onRefresh: (() async -> Void)? = nil) {
        self.init(model: model, showUser: showUser, showActions: showActions,
                  registersDestinations: registersDestinations, emptyText: emptyText,
                  scrollTitle: scrollTitle, onRefresh: onRefresh) { EmptyView() }
    }
}

private struct OptionalScrollTitle: ViewModifier {
    let title: String?

    @ViewBuilder func body(content: Content) -> some View {
        if let title {
            content.taproomScrollTitle(title)
        } else {
            content
        }
    }
}

/// A checkin opened from a particular list, so that the same checkin opened from two lists in one
/// stack (the feed, then someone's profile) are separate pushes.
struct CheckinRoute: Hashable {
    let checkin: Checkin
    let listID: UUID
}

/// Where checkins, venues and people open within a navigation stack.
struct CheckinDestinations: ViewModifier {
    let enabled: Bool
    let me: User?

    func body(content: Content) -> some View {
        if enabled {
            content
                .navigationDestination(for: CheckinRoute.self) { CheckinDetailView(checkin: $0.checkin, me: me) }
                .navigationDestination(for: Venue.self) { VenueDetailView(venue: $0).checkinBannerScrollInset() }
                .navigationDestination(for: User.self) { UserProfileView(user: $0, me: me).checkinBannerScrollInset() }
        } else {
            content
        }
    }
}

/// The Toast button at the end of a feed row's toasts.
struct ToastButton: View {
    let checkin: Checkin
    let toast: () -> Void

    var body: some View {
        Button(action: toast) {
            HStack(spacing: 4) {
                Image("toast").resizable().scaledToFit().frame(width: 18, height: 18)
                Text(checkin.youToasted ? "Toasted" : "Toast").font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 4)
        }
        .buttonStyle(TaproomChip(on: checkin.youToasted))
        .accessibilityAddTraits(checkin.youToasted ? .isSelected : [])
        .accessibilityLabel(checkin.youToasted ? "Remove toast" : "Toast")
    }
}

struct ErrorRow: View {
    let message: String
    var actionTitle = "Retry"
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text(message).font(.footnote).foregroundStyle(Taproom.muted).multilineTextAlignment(.center)
            Button(actionTitle, action: retry).buttonStyle(TaproomOutlineButton()).frame(maxWidth: 160)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

struct FeedView: View {
    let model: CheckinListModel
    @Environment(NotificationUnread.self) private var unread

    var body: some View {
        CheckinList(model: model, showActions: true, emptyText: "Your friends haven't checked in anything yet.") {
            HStack(alignment: .firstTextBaseline) {
                Text("Activity")
                    .font(.system(size: 34, weight: .heavy))
                    .tracking(-0.8)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                NotificationsBell(unread: unread)
            }
            .padding(.top, 4)
        }
        .toolbar(.hidden, for: .navigationBar)
        // The feed refreshing (first load, pull to refresh, coming back after a while) is when the
        // bell checks for friend requests and delivered pushes.
        .onChange(of: model.isRefreshing) { was, now in
            if was && !now { Task { await unread.refresh() } }
        }
    }
}

/// The Activity page's bell: opens Notifications, with a count (or just a dot) when there's
/// something new.
struct NotificationsBell: View {
    let unread: NotificationUnread

    var body: some View {
        NavigationLink(value: NotificationsRoute()) {
            Image(systemName: unread.hasUnread ? "bell.fill" : "bell")
                .font(.title3)
                .foregroundStyle(Taproom.ink)
                .frame(width: 44, height: 44)
                .overlay(alignment: .topTrailing) {
                    if unread.count > 0 {
                        TaproomCountBadge(count: unread.count).padding(.top, 2)
                    } else if unread.hasUnread {
                        Circle().fill(Taproom.amber).frame(width: 10, height: 10).padding(.top, 8).padding(.trailing, 8)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Notifications")
        .accessibilityValue(unread.count > 0 ? "\(unread.count) new" : unread.hasUnread ? "New" : "")
    }
}

/// A whole card that opens something; dims a little while pressed.
struct CardLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.99 : 1)
            .animation(.interactiveSpring(response: 0.25, dampingFraction: 0.85), value: configuration.isPressed)
    }
}
