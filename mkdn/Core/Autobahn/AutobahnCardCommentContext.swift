#if os(macOS)
    import Foundation

    /// Bridges a focused card's local rendered text to the complete backlog's
    /// comment-anchor space. Comments stay ordinary document comments while the
    /// card reader can resolve and author them against its smaller text surface.
    struct AutobahnCardCommentContext {
        let resolvedComments: ResolvedComments

        private let ownerTape: AnchorTape
        private let ownerOffset: Int

        /// Convert a selector captured in the focused card into the complete
        /// backlog's normalized tape, including global context and position hints.
        func ownerSelector(for local: CommentSelector) -> CommentSelector? {
            let lower = ownerOffset + local.start
            let upper = ownerOffset + local.end
            return CommentSelectorCapture.capture(
                normalizedRange: lower ..< upper,
                in: ownerTape
            )
        }

        static func make(
            localTape: AnchorTape,
            cardTape: AnchorTape,
            ownerTape: AnchorTape,
            entries: [CommentSidecar.Entry]
        ) -> Self? {
            guard let ownerOffset = locateLocalTape(
                localTape,
                inside: cardTape,
                inside: ownerTape
            )
            else {
                return nil
            }

            let localLength = (localTape.text as NSString).length
            guard localLength > 0,
                  let ownerBuilderRange = ownerTape.builderRange(
                      forNormalized: ownerOffset ..< (ownerOffset + localLength)
                  )
            else {
                return nil
            }

            let ownerResolved = ResolvedComments.resolve(entries, in: ownerTape)
            let localEntries = ownerResolved.active.compactMap { hit -> CommentSidecar.Entry? in
                guard hit.range.location >= ownerBuilderRange.location,
                      NSMaxRange(hit.range) <= NSMaxRange(ownerBuilderRange),
                      let normalized = ownerTape.normalizedRange(forBuilder: hit.range)
                else {
                    return nil
                }
                var entry = hit.entry
                entry.start = normalized.lowerBound - ownerOffset
                entry.end = normalized.upperBound - ownerOffset
                return entry
            }

            return Self(
                resolvedComments: ResolvedComments.resolve(localEntries, in: localTape),
                ownerTape: ownerTape,
                ownerOffset: ownerOffset
            )
        }

        /// Locate the card as a unique rendered fragment (its ID-bearing heading
        /// makes this deterministic), then locate the body inside that fragment.
        private static func locateLocalTape(
            _ localTape: AnchorTape,
            inside cardTape: AnchorTape,
            inside ownerTape: AnchorTape
        ) -> Int? {
            let local = trimmedUnits(localTape.text)
            let card = trimmedUnits(cardTape.text)
            let owner = Array(ownerTape.text.utf16)
            guard !local.units.isEmpty, !card.units.isEmpty,
                  let cardStart = uniqueOccurrence(of: card.units, in: owner),
                  let localStart = uniqueOccurrence(
                      of: local.units,
                      in: Array(cardTape.text.utf16)
                  )
            else {
                return nil
            }

            // `cardStart` points at the trimmed card's first unit, while
            // `localStart` points into the untrimmed card tape.
            return cardStart + localStart - card.leading - local.leading
        }

        private static func trimmedUnits(_ text: String) -> (units: [unichar], leading: Int) {
            let units = Array(text.utf16)
            var lower = 0
            var upper = units.count
            while lower < upper, units[lower] == 0x20 {
                lower += 1
            }
            while upper > lower, units[upper - 1] == 0x20 {
                upper -= 1
            }
            return (Array(units[lower ..< upper]), lower)
        }

        private static func uniqueOccurrence(
            of needle: [unichar],
            in haystack: [unichar]
        ) -> Int? {
            guard !needle.isEmpty, needle.count <= haystack.count else { return nil }
            var match: Int?
            for start in 0 ... haystack.count - needle.count {
                guard haystack[start ..< start + needle.count].elementsEqual(needle) else {
                    continue
                }
                if match != nil { return nil }
                match = start
            }
            return match
        }
    }
#endif
