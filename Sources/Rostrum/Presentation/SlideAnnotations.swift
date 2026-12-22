import Foundation

/// Plans contain detached parts/relationship values. All throwing work happens
/// before Slides commits the plan, so refused lifecycle operations are atomic.
extension Slides {

    private static let chartStyleRelType =
        "http://schemas.microsoft.com/office/2011/relationships/chartStyle"
    private static let chartColorStyleRelType =
        "http://schemas.microsoft.com/office/2011/relationships/chartColorStyle"
    private static let chartUserShapesRelType =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/chartUserShapes"

    private static func isAnnotation(_ relationship: Relationship) -> Bool {
        relationship.type == RelType.notesSlide
            || relationship.type == ModernComments.commentsRelType
            || relationship.type == LegacyComments.commentsRelType
    }

    private static func isOwnedSlideObject(_ relationship: Relationship) -> Bool {
        relationship.type == RelType.chart
            || relationship.type == RelType.extendedChart
            || relationship.type == SmartArt.dataRelType
            || relationship.type == SmartArt.layoutRelType
            || relationship.type == SmartArt.quickStyleRelType
            || relationship.type == SmartArt.colorsRelType
            || relationship.type == SmartArt.drawingRelType
    }

    private static func isOwnedObjectSubpart(_ relationship: Relationship) -> Bool {
        relationship.type == RelType.package
            || relationship.type == chartStyleRelType
            || relationship.type == chartColorStyleRelType
            || relationship.type == chartUserShapesRelType
            || isOwnedSlideObject(relationship)
    }

    private static let nonOwnedContentTypes: Set<String> = [
        ContentType.presentationMain,
        ContentType.presentationTemplateMain,
        ContentType.slideShowMain,
        ContentType.slide,
        ContentType.slideLayout,
        ContentType.slideMaster,
        ContentType.notesMaster,
        ContentType.notesSlide,
        ContentType.theme,
        ContentType.presProps,
        ContentType.viewProps,
        ContentType.tableStyles,
        ContentType.opcCoreProperties,
        ContentType.officeExtendedProperties,
        ContentType.officeCustomProperties,
        ModernComments.commentsContentType,
        ModernComments.authorsContentType,
        LegacyComments.contentType,
        LegacyComments.authorsContentType,
        "application/vnd.openxmlformats-officedocument.presentationml.handoutMaster+xml",
    ]

    private static func isASCIIHexDigit(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39)
            || (byte >= 0x41 && byte <= 0x46)
            || (byte >= 0x61 && byte <= 0x66)
    }

    private static func freshCloneURI(like source: PackURI, reserve: (PackURI) -> Bool) -> PackURI {
        let dir = source.baseURI == "/" ? "" : source.baseURI
        let name = source.filename
        let ext = source.ext
        var base = name
        if !ext.isEmpty { base = String(name.dropLast(ext.count + 1)) }
        let bytes = Array(base.utf8)
        var end = bytes.count
        while end > 0, bytes[end - 1] >= 0x30, bytes[end - 1] <= 0x39 {
            end -= 1
        }
        // Never split inside a %HH percent-escape sequence (e.g. Book%201 -> Book%20, Book%a5 -> Book%a5).
        if end >= 1, bytes[end - 1] == 0x25,
           end + 1 < bytes.count, isASCIIHexDigit(bytes[end]), isASCIIHexDigit(bytes[end + 1]) {
            end += 2
        } else if end >= 2, bytes[end - 2] == 0x25,
                  isASCIIHexDigit(bytes[end - 1]), end < bytes.count, isASCIIHexDigit(bytes[end]) {
            end += 1
        }
        let prefix = String(decoding: bytes[..<end], as: UTF8.self)
        let extPart = ext.isEmpty ? "" : ".\(ext)"
        var n = 1
        while true {
            let candidate = PackURI("\(dir)/\(prefix)\(n)\(extPart)")
            if reserve(candidate) { return candidate }
            n += 1
        }
    }

    func copySlideAnnotations(from source: Part, to destination: PackURI, slideID: Int) throws
        -> (relationships: [Relationship], parts: [Part], legacyAuthors: LegacyAnnotationAuthorImport?) {
        // Installed and carried entries are already indexed. Only names staged
        // by this copy are not yet visible in the package.
        var stagedNames: Set<String> = [OPCPackage.asciiLowercased(destination.value)]
        func reserve(_ uri: PackURI) -> Bool {
            !package.isPartNameReserved(uri) && stagedNames.insert(OPCPackage.asciiLowercased(uri.value)).inserted
        }
        var annotationClones: [PackURI: Part] = [:]
        var ownedObjectClones: [PackURI: Part] = [:]
        var parts: [Part] = []
        var legacyAuthors: LegacyAnnotationAuthorImport?
        var commentIDs: Set<String> = []
        if source.rels.items.contains(where: { $0.type == ModernComments.commentsRelType }) {
            for part in package.parts.values.sorted(by: { $0.uri.value < $1.uri.value })
                where part.contentType == ModernComments.commentsContentType {
                try ModernComments.visit(in: part.dom()) { element, namespace, localName in
                    if namespace == ModernComments.ns, localName == "cm" || localName == "reply",
                       let id = element[attribute: "id"] { commentIDs.insert(id.uppercased()) }
                }
            }
        }

        func cloneOwnedPart(at originalURI: PackURI) throws -> PackURI {
            if let existing = ownedObjectClones[originalURI] { return existing.uri }
            let original = try package.part(at: originalURI)
            guard original.uri != presentationPart.uri,
                  !Self.nonOwnedContentTypes.contains(original.contentType) else {
                throw RostrumError.packageInvalid(
                    "slide-owned object relationship targets non-owned part \(original.uri)"
                )
            }
            if let existing = ownedObjectClones[original.uri] {
                ownedObjectClones[originalURI] = existing
                return existing.uri
            }
            let cloneURI = Self.freshCloneURI(like: original.uri, reserve: reserve)
            let clone = try original.cloned(uri: cloneURI)
            ownedObjectClones[originalURI] = clone
            ownedObjectClones[original.uri] = clone
            parts.append(clone)

            var clonedRels: [Relationship] = []
            clonedRels.reserveCapacity(original.rels.items.count)
            for rel in original.rels.items {
                guard !rel.isExternal else {
                    clonedRels.append(rel)
                    continue
                }
                let subOriginalURI = PackURI.resolve(target: rel.target, relativeTo: original.uri.baseURI)
                let subTargetURI: PackURI
                if Self.isOwnedObjectSubpart(rel) {
                    subTargetURI = try cloneOwnedPart(at: subOriginalURI)
                } else {
                    subTargetURI = subOriginalURI
                }
                clonedRels.append(Relationship(
                    rId: rel.rId,
                    type: rel.type,
                    target: cloneURI.relativeReference(to: subTargetURI),
                    isExternal: false
                ))
            }
            clone.rels.setItems(clonedRels)
            return cloneURI
        }

        var relationships: [Relationship] = []
        for relationship in source.rels.items {
            guard !relationship.isExternal else {
                guard !Self.isAnnotation(relationship) else {
                    throw RostrumError.packageInvalid("slide annotation relationship must be internal")
                }
                relationships.append(relationship)
                continue
            }
            let originalURI = PackURI.resolve(target: relationship.target, relativeTo: source.uri.baseURI)
            var targetURI = originalURI
            if Self.isAnnotation(relationship) {
                if let clone = annotationClones[originalURI] {
                    targetURI = clone.uri
                } else {
                    let original = try package.part(at: originalURI)
                    if let existing = annotationClones[original.uri] {
                        annotationClones[originalURI] = existing
                        targetURI = existing.uri
                    } else {
                        original.flushIfDirty()
                        var n = 1
                        let prefix: String
                        if relationship.type == RelType.notesSlide { prefix = "/ppt/notesSlides/notesSlide" }
                        else if relationship.type == ModernComments.commentsRelType { prefix = "/ppt/comments/modernComment_" }
                        else { prefix = "/ppt/comments/comment" }
                        var uri = PackURI("\(prefix)\(n).xml")
                        while !reserve(uri) {
                            n += 1
                            uri = PackURI("\(prefix)\(n).xml")
                        }
                        let clone = Part(uri: uri, contentType: original.contentType, blob: try original.decodedData())
                        // Parse even notes/legacy comments during staging, without
                        // rebuilding their XML: preserve pristine unknown markup.
                        _ = try clone.dom()
                        clone.rels.setItems(original.rels.items.map { rel in
                            guard !rel.isExternal else { return rel }
                            let target = relationship.type == RelType.notesSlide && rel.type == RelType.slide
                                ? destination : PackURI.resolve(target: rel.target, relativeTo: original.uri.baseURI)
                            return Relationship(rId: rel.rId, type: rel.type,
                                target: uri.relativeReference(to: target), isExternal: false)
                        })
                        if relationship.type == ModernComments.commentsRelType {
                            try ModernComments.retargetCopy(clone, slideID: slideID, avoiding: &commentIDs)
                            clone.flushIfDirty()
                        }
                        if relationship.type == LegacyComments.commentsRelType {
                            if legacyAuthors == nil {
                                legacyAuthors = try LegacyAnnotationAuthorImport(source: package, dest: package,
                                                                                presentation: presentationPart)
                            }
                            try legacyAuthors?.remapAuthors(in: clone)
                            clone.flushIfDirty()
                        }
                        annotationClones[originalURI] = clone
                        annotationClones[original.uri] = clone
                        parts.append(clone)
                        targetURI = uri
                    }
                }
            } else if Self.isOwnedSlideObject(relationship) {
                targetURI = try cloneOwnedPart(at: originalURI)
            }
            relationships.append(Relationship(rId: relationship.rId, type: relationship.type,
                target: destination.relativeReference(to: targetURI), isExternal: false))
        }
        return (relationships, parts, legacyAuthors)
    }

    func annotationRemovalPlan(for slide: Part) throws
        -> (removed: [PackURI], retained: [(Part, [Relationship])]) {
        var removed: [PackURI] = []
        var retained: [(Part, [Relationship])] = []
        let targets = Set(slide.rels.items.filter { Self.isAnnotation($0) && !$0.isExternal }.map {
            PackURI.resolve(target: $0.target, relativeTo: slide.uri.baseURI)
        })
        for uri in targets.sorted(by: { $0.value < $1.value }) {
            let annotation = try package.part(at: uri)
            let incoming = package.parts.values.filter { part in
                part.uri != slide.uri && part.uri != uri && part.rels.items.contains {
                    !$0.isExternal && PackURI.resolve(target: $0.target, relativeTo: part.uri.baseURI) == uri
                }
            }.sorted(by: { $0.uri.value < $1.uri.value })
            if incoming.isEmpty {
                removed.append(uri)
            } else {
                // Older decks can share notes. Keep the part and move its
                // backlink to a remaining owner instead of leaving it dangling.
                let survivor = incoming.first { $0.contentType == ContentType.slide }
                let rels = annotation.rels.items.compactMap { rel -> Relationship? in
                    guard !rel.isExternal, rel.type == RelType.slide,
                          PackURI.resolve(target: rel.target, relativeTo: uri.baseURI) == slide.uri
                    else { return rel }
                    guard let survivor else { return nil }
                    return Relationship(rId: rel.rId, type: rel.type,
                        target: uri.relativeReference(to: survivor.uri), isExternal: false)
                }
                retained.append((annotation, rels))
            }
        }
        return (removed, retained)
    }
}
