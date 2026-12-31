import Preview
import SwiftUI
import UIKit

@MainActor
struct MarkdownPreviewScreen: View {
    let session: PreviewSession
    let text: String
    let position: Int
    let onPosition: (Int) -> Void
    let onEdit: () -> Void
    let openAddress: (String) async -> Bool

    @State private var scroll = ScrollPosition(idType: PreviewPage.Row.ID.self)
    @State private var reading: Int?
    @State private var preparing = false
    @State private var review: LinkReview?
    @State private var presentedReviewID: UUID?
    @State private var linkOrigin: PreviewLinkOrigin?
    @State private var horizontal: [[Int]: CGFloat] = [:]
    @AccessibilityFocusState private var focusedLink: PreviewLinkOrigin?

    private var waiting: Bool {
        guard let state = session.state else { return true }
        return state.phase == .preparing || (state.phase == .ready && state.document?.id != session.page?.document.id)
    }

    var body: some View {
        @Bindable var session = session
        VStack(spacing: 0) {
            header
            Divider()
            GeometryReader { geometry in
                content(width: max(1, geometry.size.width - 32))
                    .coordinateSpace(name: "preview-viewport")
                    .environment(\.previewViewport, CGRect(origin: .zero, size: geometry.size))
            }
        }
        .background(Color(uiColor: .systemBackground))
        .task(id: text) {
            review = nil
            await session.preview.edit(text)
        }
        .task(id: waiting) {
            preparing = false
            guard waiting else { return }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            preparing = true
        }
        .onChange(of: session.page?.document.id) { _, _ in
            horizontal.removeAll()
            restorePosition()
        }
        .onChange(of: position) { _, updated in
            if updated != reading {
                reading = updated
                restorePosition()
            }
        }
        .onChange(of: session.state?.review?.id) { _, _ in
            if let current = session.state?.review {
                presentedReviewID = current.id
                focusedLink = nil
                review = current
            }
        }
        .onDisappear {
            Task { await session.preview.leave() }
        }
        .sheet(item: $review, onDismiss: restoreLinkFocus) { link in
            PreviewLinkSheet(review: link, confirm: {
                await session.preview.dismiss(link.id, confirmed: true)
            }, openAddress: openAddress)
        }
        .alert("Falta espaço neste aparelho. Libere espaço e tente de novo.", isPresented: $session.spaceWarning) {
            Button("OK", role: .cancel) {}
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack { title; Spacer(minLength: 16); editButton }
            VStack(alignment: .leading, spacing: 4) { title; editButton }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Prévia").font(.headline).accessibilityAddTraits(.isHeader)
            Text(verbatim: session.machineName).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var editButton: some View {
        Button(action: edit) {
            Text("Editar").frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityIdentifier("preview-edit")
    }

    @ViewBuilder private func content(width: CGFloat) -> some View {
        if let page = session.page, session.state?.phase == .ready || session.state?.phase == .preparing {
            document(page, width: width)
        } else if waiting, preparing {
            ProgressView("Preparando a prévia…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.state?.phase == .empty {
            Text("Nada para visualizar.").padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.state?.phase == .overLimit {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Prévia indisponível").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text("Este texto é grande ou complexo demais para a prévia. Você ainda pode editar.")
                    Button(action: edit) {
                        Text("Editar").frame(minWidth: 44, minHeight: 44)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
    }

    private func document(_ page: PreviewPage, width: CGFloat) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(page.rows) { row in
                    PreviewRowView(row: row, session: session, width: width, documentID: page.document.id,
                                   offsets: $horizontal, focusedLink: $focusedLink, tap: tap)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 76)
        }
        .accessibilityIdentifier("preview-document")
        .scrollPosition($scroll, anchor: .top)
        .onChange(of: scroll.viewID(type: PreviewPage.Row.ID.self)) { _, id in
            guard scroll.isPositionedByUser, session.page?.document.id == page.document.id,
                  let id, let offset = page.position(of: id), reading != offset else { return }
            reading = offset
            onPosition(offset)
        }
        .onAppear { restorePosition() }
        .overlay(alignment: .bottomTrailing) {
            if let row = page.codeRow(for: scroll.viewID(type: PreviewPage.Row.ID.self)),
               case .code(let code, let line) = row.content, line > 0 {
                PreviewCopyButton(code: code.value)
                    .padding(.horizontal, 12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .padding(12)
            }
        }
    }

    private func restorePosition() {
        let offset = reading ?? position
        if let id = session.page?.row(at: offset) {
            scroll.scrollTo(id: id, anchor: .top)
        }
    }

    private func edit() {
        onPosition(reading ?? position)
        onEdit()
    }

    private func tap(_ link: PreviewLink, from origin: PreviewLinkOrigin) {
        linkOrigin = origin
        Task { await session.preview.tap(link) }
    }

    private func restoreLinkFocus() {
        let id = presentedReviewID
        presentedReviewID = nil
        Task {
            if let id { _ = await session.preview.dismiss(id) }
            focusedLink = linkOrigin
        }
    }
}

struct PreviewLinkOrigin: Hashable {
    let row: PreviewPage.Row.ID
    let cell: Int?
    let fragment: Int
    let part: Int
}

struct PreviewCopyButton: View {
    let code: PreviewDocument.Code

    var body: some View {
        Button {
            UIPasteboard.general.string = code.copy()
            AccessibilityNotification.Announcement("Copiado").post()
        } label: {
            Label("Copiar código", systemImage: "document.on.document")
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("preview-copy")
    }
}
