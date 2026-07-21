#if os(macOS)
    import AppKit
    import Testing
    @testable import mkdnLib

    @Suite("Autobahn card comments")
    @MainActor
    struct AutobahnCardCommentContextTests {
        private let backlog = """
        # Backlog

        ## Now

        ## TASK-001 · First card

        - **Status:** open

        ### Why

        Keep the repeated phrase calm.

        ## Next

        ## TASK-002 · Second card

        - **Status:** planned

        ### Why

        Keep the repeated phrase calm.

        ## Later
        """

        @Test("a card-local selector anchors to the correct duplicate in the backlog")
        func mapsLocalSelectorIntoOwnerDocument() throws {
            let board = AutobahnBoardDocument(source: backlog)
            let firstCard = try #require(board.cards.first { $0.id == "TASK-001" })
            let secondCard = try #require(board.cards.first { $0.id == "TASK-002" })
            let secondRaw = try #require(board.rawMarkdown(forCardID: secondCard.id))
            let local = render(secondCard.markdownBody)
            let owner = render(backlog)
            let emptyContext = try #require(AutobahnCardCommentContext.make(
                localTape: local.tape,
                cardTape: render(secondRaw).tape,
                ownerTape: owner.tape,
                entries: []
            ))
            let localPhrase = (local.result.attributedString.string as NSString)
                .range(of: "repeated phrase")
            let localSelector = try #require(CommentSelectorCapture.capture(
                builderRange: localPhrase,
                in: local.tape
            ))
            let ownerSelector = try #require(emptyContext.ownerSelector(for: localSelector))
            var entry = CommentSidecar.Entry(id: "card-note", body: "Second card only")
            entry.setAnchor(ownerSelector)

            let ownerResolved = ResolvedComments.resolve([entry], in: owner.tape)
            let ownerHit = try #require(ownerResolved.active.first)
            let ownerText = owner.result.attributedString.string as NSString
            let firstPhrase = ownerText.range(of: "repeated phrase")
            let secondPhrase = ownerText.range(
                of: "repeated phrase",
                range: NSRange(
                    location: NSMaxRange(firstPhrase),
                    length: ownerText.length - NSMaxRange(firstPhrase)
                )
            )
            #expect(ownerHit.range == secondPhrase)

            let secondContext = try #require(AutobahnCardCommentContext.make(
                localTape: local.tape,
                cardTape: render(secondRaw).tape,
                ownerTape: owner.tape,
                entries: [entry]
            ))
            #expect(secondContext.resolvedComments.active.map(\.id) == ["card-note"])

            let firstRaw = try #require(board.rawMarkdown(forCardID: firstCard.id))
            let firstContext = try #require(AutobahnCardCommentContext.make(
                localTape: render(firstCard.markdownBody).tape,
                cardTape: render(firstRaw).tape,
                ownerTape: owner.tape,
                entries: [entry]
            ))
            #expect(firstContext.resolvedComments.active.isEmpty)
        }

        private func render(_ markdown: String) -> (result: TextStorageResult, tape: AnchorTape) {
            let blocks = MarkdownRenderer.render(text: markdown, theme: .solarizedDark)
            let result = MarkdownTextStorageBuilder.build(blocks: blocks, theme: .solarizedDark)
            return (result, AnchorTape.build(from: result.attributedString))
        }
    }
#endif
