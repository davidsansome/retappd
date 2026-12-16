import SwiftUI

/// A checkin in the feed or on a profile: a card with who and where, the beer and its rating,
/// the comment, the photo edge to edge, and the toasts.
struct CheckinRow<MenuItems: View>: View {
    let checkin: Checkin
    /// Shows the user's avatar and name; off on a profile, where it's always the same person.
    var showUser = true
    /// Marks the card's corner when the signed-in user has had this beer. Off for their own
    /// checkins, where it'd always show.
    var showHad = false
    /// Items for the overflow menu at the top right; the menu is hidden when this is nil.
    var menu: (() -> MenuItems)?
    /// Shows a Toast button at the end of the toasts row when set.
    var toast: (() -> Void)?
    /// Whether to ask before deleting this checkin. The question points at the overflow menu.
    var confirmingDelete: Binding<Bool> = .constant(false)
    var delete: () -> Void = {}
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                header
                beer
                if let comment = checkin.comment {
                    Text(comment).font(.body).lineLimit(4)
                }
                ForEach(checkin.badges) { earned($0) }
            }
            .padding(14)

            if let p = checkin.photo, let url = p.medium ?? p.large ?? p.small {
                // Full card width, 4:3, cropped from Untappd's square photo; capped in height on iPad.
                Taproom.glassInside
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .frame(maxHeight: horizontalSizeClass == .regular ? 340 : nil)
                    .overlay { CachedImage(url: url, maxPixel: 1000).aspectRatio(contentMode: .fill) }
                    .clipped()
                    .accessibilityLabel("Photo")
            }

            let hasPurchasedRow = checkin.retailVenue != nil && toastPartner != .purchase
            let hasFriendsRow = !checkin.taggedFriends.isEmpty && toastPartner != .friends

            // With nothing else to share a row with, the shop goes in the footer, beside Toast.
            if let shop = checkin.retailVenue, hasPurchasedRow {
                purchasedAt(shop)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .overlay(alignment: .top) { if !hasPhoto { divider } }
            }

            // When toasts share the footer with Toast, tagged friends get their own row above it.
            if hasFriendsRow {
                withFriends
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .overlay(alignment: .top) { if !hasPhoto || hasPurchasedRow { divider } }
            }

            if hasFooter {
                footer
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .overlay(alignment: .top) {
                        if !hasPhoto || hasPurchasedRow || hasFriendsRow { divider }
                    }
            }

            if let c = latestComment {
                CommentRow(user: c.user, text: c.text, date: c.createdAt, avatarSize: 28, lineLimit: 3)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .overlay(alignment: .top) { divider }
            }
        }
        // Size the card to its content: in a ScrollView/LazyVStack a line-limited multi-line Text
        // (comment, style, badges, friends, latest comment) otherwise has its slot measured for
        // lines it doesn't draw, leaving a bigger gap under the card. The lineLimits still apply
        // at the width the card is given.
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(Taproom.ink)
        .background(Taproom.card)
        .clipShape(cardShape)
        .overlay(cardShape.stroke(Taproom.border))
        // On top of the border, filling the card's square corner.
        .overlay(alignment: .topTrailing) {
            if hadCorner { HadCorner() }
        }
    }

    private var hasPhoto: Bool { checkin.photo.flatMap { $0.medium ?? $0.large ?? $0.small } != nil }

    private var hadCorner: Bool { showHad && checkin.beer.map({ HadBeers.shared.has($0.bid, fallback: $0.hasHad) }) == true }

    /// Rounded, except for a square top-right corner under the "had it" corner.
    private var cardShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 16,
                               topTrailingRadius: hadCorner ? 0 : 16)
    }

    /// Who and when on the first line, where (opening the venue) on the second, with the
    /// overflow menu.
    private var header: some View {
        HStack(spacing: 10) {
            if showUser { Avatar(url: checkin.user?.avatar, size: 36) }
            VStack(alignment: .leading, spacing: 1) {
                whoWhen
                if let v = checkin.venue {
                    NavigationLink(value: v) {
                        HStack(spacing: 3) {
                            Text(v.name).lineLimit(1)
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                                .foregroundStyle(Taproom.muted)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the venue")
                }
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let menu {
                Menu(content: menu) {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Taproom.muted)
                        .frame(width: 44, height: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More")
                .deleteCheckinConfirmation(isPresented: confirmingDelete, delete: delete)
                .padding(.trailing, -12)  // line the dots up with the content's trailing edge
            }
        }
    }

    /// The name, then the time: on one line when they fit, otherwise the time drops under the
    /// name so the name is never squeezed out.
    private var whoWhen: some View {
        let when = checkin.createdAt.map { RelativeTime.string($0) }
        return Group {
            if showUser, let u = checkin.user {
                NameWhenLine(name: u.shortName, when: when)
            } else if let when {
                Text(when).foregroundStyle(Taproom.muted).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The beer, with the rating as the card's hero on the right and the serving style under it:
    /// name, then brewery, then style, as the official app orders them.
    private var beer: some View {
        HStack(alignment: .center, spacing: 12) {
            BeerLabel(beer: checkin.beer?.label, brewery: checkin.brewery?.label, size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(checkin.beer?.name ?? "Unknown beer")
                    .font(.system(size: 22, weight: .heavy))
                    .tracking(-0.4)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                if let b = checkin.brewery?.name {
                    Text(b).font(.subheadline).foregroundStyle(Taproom.muted).lineLimit(1)
                }
                if let style = checkin.beer?.style {
                    Text(style).font(.caption).foregroundStyle(Taproom.muted).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if checkin.rating != nil || checkin.servingType != nil {
                VStack(alignment: .trailing, spacing: 4) {
                    if let r = checkin.rating { TaproomRating(rating: r, size: 30) }
                    if let s = checkin.servingType {
                        HStack(spacing: 4) {
                            ServingIcon(name: s, size: 15)
                            Text(s).font(.caption).foregroundStyle(Taproom.muted).lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .fixedSize()
            }
        }
    }

    private var divider: some View { Rectangle().fill(Taproom.border).frame(height: 1) }

    /// Where the beer was bought, on a row of its own under the beer; opens the shop.
    private func purchasedAt(_ shop: Venue) -> some View {
        NavigationLink(value: shop) {
            HStack(spacing: 4) {
                Image(systemName: "bag").foregroundStyle(Taproom.amber)
                (Text("Purchased at ").foregroundStyle(Taproom.muted) + Text(shop.name).foregroundStyle(Taproom.ink))
                    .lineLimit(1)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Taproom.muted)
                Spacer(minLength: 0)
            }
            .font(.caption)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the shop")
    }

    /// "Earned the Pale as the Moon (Level 98) badge", with the badge's picture.
    @ViewBuilder private func earned(_ b: Checkin.Badge) -> some View {
        let line = HStack(spacing: 8) {
            CachedImage(url: b.image, maxPixel: 72).frame(width: 22, height: 22).clipShape(Circle())
                .accessibilityHidden(true)
            (Text("Earned the ").foregroundStyle(Taproom.muted) + Text(b.name).fontWeight(.semibold)
             + Text(" badge").foregroundStyle(Taproom.muted))
                .font(.caption).lineLimit(2)
        }
        if let route = BeerBreweryRoute.badge(of: b) {
            // A link of its own inside the card's link, like the venue: it wins the tap, and the
            // rest of the card still opens the check-in.
            NavigationLink(value: route) {
                HStack(spacing: 4) {
                    line
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Taproom.muted)
                }
                .frame(minHeight: 28, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the badge")
        } else {
            line
        }
    }

    /// The newest comment, previewed under the card's toasts.
    private var latestComment: Checkin.Comment? {
        checkin.comments.max { ($0.createdAt ?? .distantPast, $0.id) < ($1.createdAt ?? .distantPast, $1.id) }
    }

    private var hasFooter: Bool {
        checkin.toastCount > 0 || checkin.commentCount > 0 || !checkin.taggedFriends.isEmpty || toast != nil
    }

    /// What shares a row with the Toast button; see `ToastPartner`.
    private var toastPartner: ToastPartner {
        ToastPartner.choose(toasts: checkin.toastCount, friends: !checkin.taggedFriends.isEmpty,
                            purchase: checkin.retailVenue != nil, hasToastButton: toast != nil)
    }

    /// The Toast button shares its row with the toasts, else the friends, else the shop (see
    /// `ToastPartner`). When toasts take this row, tagged friends get their own row above it.
    private var footer: some View {
        HStack(alignment: .center, spacing: 10) {
            switch toastPartner {
            case .toasts:
                toastList
            case .friends:
                withFriends
            case .purchase:
                if let shop = checkin.retailVenue { purchasedAt(shop) }
            case .none:
                EmptyView()
            }
            Spacer(minLength: 0)
            actions
        }
    }

    private var withFriends: some View {
        let options = CheckInOptions.shared
        let sorted = User.sortedFriendsFirst(checkin.taggedFriends, friendIDs: options.friendIDs, selfID: options.meID)
        return CheckinUserList(users: sorted) {
            Text("With:").foregroundStyle(Taproom.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("With " + sorted.map(\.displayName).formatted(.list(type: .and)))
    }

    private var toastList: some View {
        let options = CheckInOptions.shared
        let sorted = User.sortedFriendsFirst(checkin.toasters, friendIDs: options.friendIDs, selfID: options.meID)
        return CheckinUserList(users: sorted, extraCount: max(0, checkin.toastCount - checkin.toasters.count)) {
            ToastPrefixIcon()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(checkin.toastCount) \(checkin.toastCount == 1 ? "toast" : "toasts")")
    }

    /// The comment count and the Toast button, at the right of the footer.
    @ViewBuilder private var actions: some View {
        if checkin.commentCount > 0 {
            Label("\(checkin.commentCount)", systemImage: "bubble.right")
                .font(.caption).foregroundStyle(Taproom.muted).labelStyle(TightLabel())
                .fixedSize()
                .accessibilityLabel("\(checkin.commentCount) comments")
        }
        if let toast { ToastButton(checkin: checkin, toast: toast) }
    }
}

/// What the card's Toast button shares a row with, in order of preference: the toasts, the tagged
/// friends, the shop it was bought at. It sits alone only when the card has none of those.
enum ToastPartner: Equatable {
    case toasts, friends, purchase, none

    static func choose(toasts: Int, friends: Bool, purchase: Bool, hasToastButton: Bool) -> ToastPartner {
        if toasts > 0 { return .toasts }
        if friends { return .friends }
        // Without a Toast button (a profile) the shop keeps its own row above the footer.
        if purchase && hasToastButton { return .purchase }
        return .none
    }
}

extension CheckinRow where MenuItems == EmptyView {
    init(checkin: Checkin, showUser: Bool = true) {
        self.init(checkin: checkin, showUser: showUser, menu: nil, toast: nil)
    }
}

extension View {
    /// Asks before deleting a checkin. The system points the question at the view this is on, so
    /// put it on the button that offered the delete (the overflow menu), not on the whole screen.
    func deleteCheckinConfirmation(isPresented: Binding<Bool>, delete: @escaping () -> Void) -> some View {
        confirmationDialog("Delete this checkin?", isPresented: isPresented, titleVisibility: .visible) {
            Button("Delete", role: .destructive, action: delete)
        } message: {
            Text("This can't be undone.")
        }
    }
}

/// What a checkin's overflow (and context) menu offers: checking in the beer, and editing or
/// deleting the checkin when it's the user's own.
struct CheckinMenuItems: View {
    let checkin: Checkin
    let isMine: Bool
    let checkIn: (BeerLite) -> Void
    let edit: () -> Void
    let delete: () -> Void
    @Environment(\.openURL) private var openURL

    /// Whether there's anything to show at all.
    static func hasItems(_ c: Checkin, isMine: Bool) -> Bool {
        isMine || c.beerLite != nil || UntappdWebURL.flagCheckin(c.id) != nil
    }

    var body: some View {
        if let b = checkin.beerLite {
            Button("Check in this beer", systemImage: "plus.circle") { checkIn(b) }
        }
        if isMine {
            Divider()
            Button("Edit checkin", systemImage: "pencil", action: edit)
            Button("Delete checkin", systemImage: "trash", role: .destructive, action: delete)
        } else if let url = UntappdWebURL.flagCheckin(checkin.id) {
            Divider()
            Button("Flag checkin", systemImage: "flag", role: .destructive) { openURL(url) }
        }
    }
}

/// A wrapping row of users (avatar + short name, no chip border) led by a prefix, capped at
/// `maxLines` (default 2) with a trailing "+n" count whenever users are hidden client-side or
/// `extraCount > 0`. Used in a checkin card's footer for both tagged friends and toasts.
struct CheckinUserList<Prefix: View>: View {
    let users: [User]
    var extraCount: Int = 0
    var maxLines: Int = 2
    @ViewBuilder var prefix: () -> Prefix
    @ScaledMetric(relativeTo: .caption) private var avatarSize: CGFloat = 20

    var body: some View {
        // Deduplicate by User.id so ForEach keeps stable avatar identity across re-sorts.
        var seen = Set<Int>()
        let unique = users.filter { seen.insert($0.id).inserted }
        let candidates = Array(unique.prefix(ElidingFlowLayout.maxCandidates))
        let baseExtra = max(0, extraCount) + max(0, unique.count - candidates.count)
        let badgeCount = baseExtra > 0 ? candidates.count + 1 : candidates.count
        return ElidingFlowLayout(
            maxLines: maxLines,
            spacing: 8,
            verticalSpacing: 4,
            hasBaseExtra: baseExtra > 0
        ) {
            prefix()
                .layoutValue(key: ElidingFlowRoleKey.self, value: .prefix)
            ForEach(candidates) { u in
                HStack(spacing: 4) {
                    Avatar(url: u.avatar, size: avatarSize)
                        .accessibilityHidden(true)
                    Text(u.shortName)
                        .foregroundStyle(Taproom.ink)
                        .lineLimit(1)
                }
                .layoutValue(key: ElidingFlowRoleKey.self, value: .user)
            }
            ForEach(0..<badgeCount, id: \.self) { shown in
                let hidden = (candidates.count - shown) + baseExtra
                Text(shown == 0 ? "\(hidden)" : "+\(hidden)")
                    .foregroundStyle(Taproom.muted)
                    .lineLimit(1)
                    .accessibilityHidden(true)
                    .layoutValue(key: ElidingFlowRoleKey.self, value: .badge(shown: shown))
            }
        }
        .clipped()
        .font(.caption)
    }
}

enum ElidingFlowRole: Equatable {
    case prefix
    case user
    case badge(shown: Int)
}

struct ElidingFlowRoleKey: LayoutValueKey {
    static let defaultValue: ElidingFlowRole = .user
}

/// Wraps prefix and user items into at most `maxLines` rows. When not all users fit or
/// `hasBaseExtra` is true, places the corresponding `.badge(shown:)` subview at the end of the
/// last row, popping trailing users if needed so the badge always fits within `maxLines`.
struct ElidingFlowLayout: Layout {
    /// Upper bound on candidate user views handed to layout: more than can ever fit in 2 lines on
    /// any iOS/iPadOS screen, keeping layout bounded even for huge lists.
    static let maxCandidates = 40

    var maxLines: Int = 2
    var spacing: CGFloat = 8
    var verticalSpacing: CGFloat? = nil
    var hasBaseExtra: Bool

    private var rowSpacing: CGFloat { verticalSpacing ?? spacing }

    struct Row: Equatable {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0

        mutating func append(_ index: Int, size: CGSize, spacing: CGFloat) {
            width = indices.isEmpty ? size.width : width + spacing + size.width
            height = max(height, size.height)
            indices.append(index)
        }

        mutating func removeLast(sizes: [Int: CGSize], spacing: CGFloat) {
            guard !indices.isEmpty else { return }
            indices.removeLast()
            width = 0
            height = 0
            for (offset, idx) in indices.enumerated() {
                guard let size = sizes[idx] else { continue }
                width = offset == 0 ? size.width : width + spacing + size.width
                height = max(height, size.height)
            }
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + rowSpacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        var placed = Set<Int>()
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for i in row.indices {
                placed.insert(i)
                let prop = fitting(subviews[i], width: bounds.width)
                let size = subviews[i].sizeThatFits(prop)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: prop)
                x += size.width + spacing
            }
            y += row.height + rowSpacing
        }
        let hidden = CGPoint(x: bounds.maxX + 10_000, y: bounds.maxY + 10_000)
        for i in subviews.indices where !placed.contains(i) {
            subviews[i].place(at: hidden, proposal: ProposedViewSize(width: 0, height: 0))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var prefixIndices: [Int] = []
        var userIndices: [Int] = []
        var badgeIndices: [Int: Int] = [:]
        for i in subviews.indices {
            switch subviews[i][ElidingFlowRoleKey.self] {
            case .prefix: prefixIndices.append(i)
            case .user: userIndices.append(i)
            case .badge(let shown): badgeIndices[shown] = i
            }
        }
        return Self.arrange(
            width: width,
            maxLines: maxLines,
            spacing: spacing,
            prefixIndices: prefixIndices,
            userIndices: userIndices,
            badgeIndices: badgeIndices,
            hasBaseExtra: hasBaseExtra
        ) { idx in
            subviews[idx].sizeThatFits(fitting(subviews[idx], width: width))
        }
    }

    /// Pure arrangement algorithm, separated from `LayoutSubviews` so every edge case can be
    /// unit-tested deterministically without `UIHostingController` timing.
    static func arrange(
        width: CGFloat,
        maxLines: Int,
        spacing: CGFloat,
        prefixIndices: [Int],
        userIndices: [Int],
        badgeIndices: [Int: Int],
        hasBaseExtra: Bool,
        measure: (Int) -> CGSize
    ) -> [Row] {
        let limit = max(1, maxLines)
        // Small tolerance prevents sub-pixel rounding between sizeThatFits and placeSubviews
        // from dropping an item that just fit.
        let maxWidth = width.isFinite ? width + 0.01 : .infinity

        var sizes: [Int: CGSize] = [:]
        var rows: [Row] = []

        for idx in prefixIndices {
            let size = measure(idx)
            sizes[idx] = size
            if rows.isEmpty {
                rows.append(Row(indices: [idx], width: size.width, height: size.height))
            } else {
                let needed = rows[rows.count - 1].width + spacing + size.width
                if needed <= maxWidth || rows.count >= limit {
                    rows[rows.count - 1].append(idx, size: size, spacing: spacing)
                } else {
                    rows.append(Row(indices: [idx], width: size.width, height: size.height))
                }
            }
        }
        let prefixItemCount = rows.reduce(0) { $0 + $1.indices.count }

        var shown = 0
        for idx in userIndices {
            let size = measure(idx)
            sizes[idx] = size
            if rows.isEmpty {
                rows.append(Row(indices: [idx], width: size.width, height: size.height))
                shown += 1
            } else {
                let needed = rows[rows.count - 1].width + spacing + size.width
                if needed <= maxWidth {
                    rows[rows.count - 1].append(idx, size: size, spacing: spacing)
                    shown += 1
                } else if rows.count < limit {
                    rows.append(Row(indices: [idx], width: size.width, height: size.height))
                    shown += 1
                } else {
                    break
                }
            }
        }

        if shown < userIndices.count || hasBaseExtra {
            while true {
                guard let badgeIdx = badgeIndices[shown] else { break }
                let badgeSize = measure(badgeIdx)
                sizes[badgeIdx] = badgeSize
                if rows.isEmpty {
                    rows.append(Row(indices: [badgeIdx], width: badgeSize.width, height: badgeSize.height))
                    break
                }
                let lastRow = rows[rows.count - 1]
                let needed = lastRow.indices.isEmpty ? badgeSize.width : lastRow.width + spacing + badgeSize.width
                if needed <= maxWidth {
                    rows[rows.count - 1].append(badgeIdx, size: badgeSize, spacing: spacing)
                    break
                } else if rows.count < limit {
                    rows.append(Row(indices: [badgeIdx], width: badgeSize.width, height: badgeSize.height))
                    break
                } else if shown > 0, rows.reduce(0, { $0 + $1.indices.count }) > prefixItemCount {
                    rows[rows.count - 1].removeLast(sizes: sizes, spacing: spacing)
                    if rows[rows.count - 1].indices.isEmpty {
                        rows.removeLast()
                    }
                    shown -= 1
                } else {
                    rows[rows.count - 1].append(badgeIdx, size: badgeSize, spacing: spacing)
                    break
                }
            }
        }

        return rows
    }

    private func fitting(_ subview: LayoutSubview, width: CGFloat) -> ProposedViewSize {
        ProposedViewSize(width: width.isFinite ? width : nil, height: nil)
    }
}

private struct ToastPrefixIcon: View {
    @ScaledMetric(relativeTo: .caption) private var size: CGFloat = 18

    var body: some View {
        Image("toast").resizable().scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(Taproom.muted)
            .accessibilityHidden(true)
    }
}

/// "Name · time" in one line when it fits, otherwise the name with the time on a second line.
/// The name only truncates (after two lines) when it alone is too long; the time never pushes
/// it out. Fonts come from the environment.
struct NameWhenLine: View {
    let name: String
    let when: String?

    var body: some View {
        if let when {
            ViewThatFits(in: .horizontal) {
                (Text(name).fontWeight(.semibold) + Text(" · " + when).foregroundStyle(Taproom.muted))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).fontWeight(.semibold).lineLimit(2)
                    Text(when).foregroundStyle(Taproom.muted)
                }
            }
        } else {
            Text(name).fontWeight(.semibold).lineLimit(2)
        }
    }
}

/// A checkin as one row, for lists of many checkins at one place (a venue's): who and how long
/// ago, the beer, a thumbnail of the photo, and the rating.
struct CompactCheckinRow: View {
    let checkin: Checkin

    var body: some View {
        HStack(spacing: 12) {
            Avatar(url: checkin.user?.avatar, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                NameWhenLine(name: checkin.user?.shortName ?? "Someone",
                             when: checkin.createdAt.map { RelativeTime.short($0) })
                .font(.footnote)
                Text(checkin.beer?.name ?? "Unknown beer")
                    .font(.body.weight(.heavy)).tracking(-0.2).lineLimit(1)
                let meta = [checkin.brewery?.name, checkin.servingType].compactMap { $0 }.joined(separator: " · ")
                if !meta.isEmpty {
                    Text(meta).font(.footnote).foregroundStyle(Taproom.muted).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let url = checkin.photo?.small ?? checkin.photo?.medium {
                CachedImage(url: url, maxPixel: 150) { Taproom.glassInside }
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Photo")
            }
            if let r = checkin.rating { TaproomRating(rating: r, size: 22) }
        }
        .foregroundStyle(Taproom.ink)
        .padding(.vertical, 10)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct Avatar: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        CachedImage(url: url, maxPixel: size * 3) {
            ZStack {
                Taproom.glassInside
                Image(systemName: "person.fill").font(.system(size: size * 0.45)).foregroundStyle(Taproom.glassRim)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

/// Lays children out left to right, wrapping to new rows.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4
    var verticalSpacing: CGFloat? = nil

    private var rowSpacing: CGFloat { verticalSpacing ?? spacing }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + rowSpacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.indices {
                let proposal = fitting(subviews[i], width: bounds.width)
                let size = subviews[i].sizeThatFits(proposal)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: proposal)
                x += size.width + spacing
            }
            y += row.height + rowSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(fitting(subviews[i], width: width))
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var r = rows[rows.count - 1]
            r.width = r.indices.isEmpty ? size.width : r.width + spacing + size.width
            r.height = max(r.height, size.height)
            r.indices.append(i)
            rows[rows.count - 1] = r
        }
        return rows
    }

    /// The size to offer a subview: its ideal size, but no wider than a whole row, so a long chip
    /// (a venue with a very long name, say) truncates rather than running off the edge.
    private func fitting(_ subview: LayoutSubview, width: CGFloat) -> ProposedViewSize {
        let ideal = subview.sizeThatFits(.unspecified)
        return ideal.width > width ? ProposedViewSize(width: width, height: nil) : .unspecified
    }
}

/// Icon for a serving style, drawn amber by default; a generic glass for styles without one.
struct ServingIcon: View {
    let name: String
    var color: Color = Taproom.amber
    @ScaledMetric private var size: CGFloat

    init(name: String, size: CGFloat, color: Color = Taproom.amber) {
        self.name = name
        self.color = color
        _size = ScaledMetric(wrappedValue: size)
    }

    static func assetName(for name: String) -> String? {
        let key = name.lowercased().filter(\.isLetter)
        let known: Set = ["draft", "bottle", "can", "cask", "crowler", "growler", "taster",
                          "nitro", "box", "sidepull", "tank", "slushie"]
        return known.contains(key) ? "serving-\(key)" : nil
    }

    var body: some View {
        Group {
            if let asset = Self.assetName(for: name) {
                Image(asset).resizable().scaledToFit()
            } else {
                Image(systemName: "wineglass").resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .foregroundStyle(color)
        .accessibilityHidden(true)
    }
}

struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon; configuration.title }
    }
}

enum RelativeTime {
    @MainActor private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    /// A compact age for tight rows: "now", "12m", "5h", "Yesterday", "3d", then "14 Sep", or
    /// "Jun 2025" in an earlier year.
    static func short(
        _ date: Date,
        now: Date? = nil,
        calendar: Calendar? = nil,
        locale: Locale? = nil
    ) -> String {
        let clock = AppClock.current
        let now = now ?? clock.now
        let calendar = calendar ?? clock.calendar
        let locale = locale ?? clock.locale
        let age = now.timeIntervalSince(date)
        if age < 60 { return "now" }
        if age < 3600 { return "\(Int(age / 60))m" }
        if calendar.isDate(date, inSameDayAs: now) { return "\(Int(age / 3600))h" }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: y) {
            return "Yesterday"
        }
        if age < 7 * 86_400 { return "\(max(2, Int(age / 86_400)))d" }
        let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        let base = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).locale(locale)
        return date.formatted(sameYear ? base.day().month(.abbreviated) : base.month(.abbreviated).year())
    }

    /// Buckets for grouping a list by how recent each item is.
    enum Bucket: Int, CaseIterable, Comparable {
        case lastHour, today, thisWeek, earlier

        var title: String {
            switch self {
            case .lastHour: "Last hour"
            case .today: "Today"
            case .thisWeek: "This week"
            case .earlier: "Earlier"
            }
        }

        init(_ date: Date, now: Date? = nil, calendar: Calendar? = nil) {
            let clock = AppClock.current
            let now = now ?? clock.now
            let calendar = calendar ?? clock.calendar
            let age = now.timeIntervalSince(date)
            if age < 3600 { self = .lastHour }
            else if calendar.isDate(date, inSameDayAs: now) { self = .today }
            else if age < 7 * 86_400 { self = .thisWeek }
            else { self = .earlier }
        }

        static func < (a: Bucket, b: Bucket) -> Bool { a.rawValue < b.rawValue }
    }

    /// "16 minutes ago" within the last day, otherwise an absolute date and time.
    static func string(
        _ date: Date,
        now: Date? = nil,
        calendar: Calendar? = nil,
        locale: Locale? = nil
    ) -> String {
        let clock = AppClock.current
        let now = now ?? clock.now
        let calendar = calendar ?? clock.calendar
        let locale = locale ?? clock.locale
        let age = now.timeIntervalSince(date)
        if age < 60 { return "just now" }
        if age < 86_400 {
            if Thread.isMainThread {
                return MainActor.assumeIsolated {
                    if relative.calendar != calendar { relative.calendar = calendar }
                    if relative.locale != locale { relative.locale = locale }
                    return relative.localizedString(for: date, relativeTo: now)
                }
            }
            let f = RelativeDateTimeFormatter()
            f.unitsStyle = .full
            f.calendar = calendar
            f.locale = locale
            return f.localizedString(for: date, relativeTo: now)
        }
        let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        let base = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).locale(locale)
        return date.formatted(sameYear
            ? base.day().month(.abbreviated).hour().minute()
            : base.day().month(.abbreviated).year().hour().minute())
    }
}
