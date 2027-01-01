#if DEBUG
  import Core
  import CoreImage
  import Foundation
  import Testing

  @MainActor
  struct CaregiverInviteTests {
    /// The camera must read back exactly what the picture was made from, also smaller on screen.
    @Test func pictureCarriesTheWholeCode() async throws {
      let owner = EncryptedAppPhone(PretendLogServer())
      await owner.create()
      let invite = try await owner.inviteCode()
      let key = try LogKeyCode(text: invite).key
      let keyOnly = LogKeyCode(key: key).text
      for code in [invite, keyOnly] {
        let picture = CIImage(cgImage: try #require(KeyCodePicture.image(of: code)))
        // 250 points at 3 pixels, less the white edge of 32 points.
        let scale = (250 - 64) * 3 / picture.extent.width
        let shown = picture.samplingNearest()
          .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let reader = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)
        let read = reader?.features(in: framed(shown)).compactMap {
          ($0 as? CIQRCodeFeature)?.messageString
        }
        #expect(read == [code])
        #expect(try LogKeyCode(text: code).key.logID == owner.member?.log)
      }
    }

    private func framed(_ picture: CIImage) -> CIImage {
      picture.composited(
        over: CIImage(color: .white).cropped(to: picture.extent.insetBy(dx: -96, dy: -96)))
    }

    @Test(arguments: [false, true])
    func inviteReconcilesAtExpiryAndOnReturn(joinWhileAway: Bool) async throws {
      let server = PretendLogServer()
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      let code = try await owner.inviteCode()
      let expired = MembershipInvite(code: code, expiresAt: .distantPast)
      owner.flow.invite = expired
      if joinWhileAway {
        await owner.flow.watchInvite(expired, resuming: false)
        #expect(owner.flow.invite != nil)
      }
      await guest.scan(code)
      await owner.flow.watchInvite(expired, resuming: joinWhileAway)
      #expect(owner.flow.invite == nil)
      #expect(owner.flow.roster?.last?.displayName == "Sage")
    }

    @Test func spokenInviteExpiry() {
      #expect(MembershipInvite.label(seconds: 599).hasSuffix("10 minutes"))
      #expect(MembershipInvite.label(seconds: 60).hasSuffix("1 minute"))
      #expect(MembershipInvite.label(seconds: 59).hasSuffix("less than a minute"))
    }

    @Test func badCodesChangeNothing() async throws {
      let server = PretendLogServer()
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      await guest.scan(String(repeating: "A", count: 32))
      #expect(guest.flow.message?.hasPrefix("That iPhone has an older version") == true)
      await guest.scan("https://example.invalid")
      #expect(guest.flow.message == CaregiverFlow.codeMessage)
      server.change { $0.inviteSeconds = -1 }
      await guest.scan(try await owner.inviteCode())
      #expect(guest.flow.message == CaregiverFlow.unusableInviteMessage)
      #expect(guest.member == nil && server.state.logs.values.first?.members.count == 1)
    }
  }
#endif
