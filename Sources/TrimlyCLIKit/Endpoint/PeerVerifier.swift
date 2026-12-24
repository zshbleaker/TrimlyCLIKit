//
//  PeerVerifier.swift
//  TrimlyCLIKit
//
//  Who is on the other end of a connected socket. Both sides verify each other
//  in the same way, from what the kernel says about the peer and never from
//  anything the peer sends:
//
//      getpeereid               the same user as us
//      LOCAL_PEERTOKEN          the peer's audit token
//      SecCodeCopyGuest…        its running code, by audit token *and*
//                               `kSecGuestAttributeDynamicCode: true` (without
//                               it two sandboxed peers get errSecErrnoBase +
//                               EPERM)
//      SecCodeCheckValidity     strict, against "Apple anchor, our team, this
//                               exact identifier"
//      kSecCodeInfoTeam…        our team again, from the signature that has just
//                               been checked (see `requirementText`)
//      SecCodeCopyPath          for the tool: is it the copy of the app this
//                               tool is embedded in? (May name the bundle or
//                               its main executable.)
//
//  A failure never degrades to "the same user is enough". The team comes from
//  our own signature, so an unsigned or ad hoc build has none and can neither
//  serve nor connect.
//
//  All of this is about the process that used the other end last, at the moment
//  of the check. Bytes can come from another one: a process can write and then
//  `exec` the right tool, or start the right app with a listening socket that
//  its own child answers. So the tool calls `confirm` when it has received the
//  handshake answer, and the app when it has received a request. A request that
//  arrived before the app's handshake answer went out is not from the tool,
//  which waits for that answer. Do not `confirm` after a last reply: the app may
//  have hung up by then.
//

import Darwin
import Foundation
import Security

/// A peer that passed the check, and how to recognize it again.
struct VerifiedPeer: Equatable, Sendable {
    /// Names one run of one program: a process gets another when it calls `exec`.
    let auditToken: Data
    /// The path of its code when it could be read, for diagnostics.
    let path: String?
}

enum PeerVerifier {
    /// Verifies the peer of a connected AF_UNIX descriptor: the same user, then its
    /// running code against "Apple anchor, `team`, `identifier`". With a `bundlePath`
    /// the peer must also be that bundle (or its main executable), else
    /// `.differentAppInstance(<the peer's bundle>)`.
    ///
    /// A peer that has gone away is `.disconnected`, not rejected.
    ///
    /// Synchronous, and may wait for a system service: call it off the main actor and
    /// off the cooperative pool.
    @discardableResult
    static func verify(descriptor: Int32, team: String, identifier: String, bundlePath: String?) throws -> VerifiedPeer {
        guard CodeIdentity.isPlausibleTeam(team) else { throw TransportError.peerRejected("invalidTeamIdentifier") }
        guard EndpointConfiguration.isUsable(identifier) else { throw TransportError.peerRejected("invalidIdentifier") }

        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(descriptor, &uid, &gid) == 0 else { throw failure(of: "getpeereid", errno) }
        guard uid == getuid() else { throw TransportError.peerRejected("peerUIDRejected") }

        let token = try auditToken(ofPeerOn: descriptor)
        var code: SecCode?
        let attributes: [String: Any] = [
            kSecGuestAttributeAudit as String: token,
            kSecGuestAttributeDynamicCode as String: true,
        ]
        let guest = SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code)
        guard guest == errSecSuccess, let code else {
            throw TransportError.peerRejected("peerCodeUnavailable: \(guest)")
        }

        var requirement: SecRequirement?
        let rule = requirementText(team: team, identifier: identifier)
        let parsed = SecRequirementCreateWithString(rule as CFString, [], &requirement)
        guard parsed == errSecSuccess, let requirement else {
            throw TransportError.peerRejected("invalidCodeRequirement: \(parsed)")
        }
        let validity = SecCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement)
        guard validity == errSecSuccess else {
            throw TransportError.peerRejected("peerSignatureRejected: \(validity)")
        }
        guard CodeIdentity.teamIdentifier(of: code) == team else {
            throw TransportError.peerRejected("peerTeamRejected")
        }

        let path = self.path(of: code)
        if let bundlePath {
            guard let path else { throw TransportError.peerRejected("peerPathUnavailable") }
            let bundle = self.bundle(containing: path)
            guard bundle == CodeIdentity.canonicalPath(bundlePath) else {
                throw TransportError.differentAppInstance(bundle)
            }
        }
        return VerifiedPeer(auditToken: token, path: path)
    }

    /// Throws unless `peer` is still the one that used the other end last. Cheap: it
    /// asks only the kernel.
    static func confirm(_ peer: VerifiedPeer, descriptor: Int32) throws {
        guard try auditToken(ofPeerOn: descriptor) == peer.auditToken else {
            throw TransportError.peerRejected("peerChanged")
        }
    }

    /// What the peer's signature must satisfy, in the code requirement language.
    ///
    /// The certificate of a developer names the team. For the App Store and for
    /// TestFlight, Apple signs the app and the tool again with certificates of its
    /// own, which do not; the two extensions mark those, and only Apple can issue
    /// them. The team is then only in the code directory, which is why `verify`
    /// compares that too.
    static func requirementText(team: String, identifier: String) -> String {
        "anchor apple generic and identifier \"\(identifier)\" and ("
            + "certificate leaf[subject.OU] = \"\(team)\""
            + " or certificate leaf[field.1.2.840.113635.100.6.1.9] exists"
            + " or certificate leaf[field.1.2.840.113635.100.6.1.25.1] exists)"
    }

    /// The process that last used the other end, as the kernel names it.
    static func auditToken(ofPeerOn descriptor: Int32) throws -> Data {
        var token = Data(count: MemoryLayout<audit_token_t>.size)
        var size = socklen_t(token.count)
        let status = token.withUnsafeMutableBytes {
            getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERTOKEN, $0.baseAddress, &size)
        }
        guard status == 0 else { throw failure(of: "getsockopt(LOCAL_PEERTOKEN)", errno) }
        guard Int(size) == MemoryLayout<audit_token_t>.size else {
            throw TransportError.peerRejected("peerTokenUnavailable")
        }
        return token
    }

    private static func failure(of operation: String, _ code: Int32) -> TransportError {
        code == ENOTCONN ? .disconnected : .system(operation, code)
    }

    private static func path(of code: SecCode) -> String? {
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var url: CFURL?
        guard SecCodeCopyPath(staticCode, [], &url) == errSecSuccess, let url else { return nil }
        return CodeIdentity.canonicalPath((url as URL).path(percentEncoded: false))
    }

    /// `…/X.app/Contents/MacOS/X` → `…/X.app`. A path to a bundle stays as it is.
    static func bundle(containing path: String) -> String {
        let macOS = URL(fileURLWithPath: path).deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents", app.pathExtension == "app" else {
            return path
        }
        return CodeIdentity.canonicalPath(app.path(percentEncoded: false))
    }
}
