import XCTest

@testable import AstraKit

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

final class PlexHomeTests: XCTestCase {
  func testUsersDecodeTheV2ListOwnerFirst() async throws {
    let json = """
      {"id":1,"name":"KP's Home","users":[
        {"id":22,"uuid":"b2","title":"Sam","username":"","thumb":"https://plex.tv/users/b2/avatar","restricted":true,"protected":"0","admin":false},
        {"id":11,"uuid":"a1","title":"kp@example","friendlyName":"KP","restricted":false,"protected":true,"admin":true}
      ]}
      """
    let transport = FakeTransport { request in
      XCTAssertEqual(request.url?.host, "clients.plex.tv")
      XCTAssertEqual(request.url?.path, "/api/v2/home/users")
      XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "owner")
      return (200, Data(json.utf8))
    }
    let users = try await PlexHomeClient(info: testInfo, transport: transport).users(token: "owner")
    XCTAssertEqual(users.map(\.id), [11, 22])
    XCTAssertEqual(users[0].displayName, "KP")
    XCTAssertTrue(users[0].protected)
    XCTAssertTrue(users[0].admin)
    XCTAssertEqual(users[1].displayName, "Sam")
    XCTAssertTrue(users[1].restricted)
    XCTAssertFalse(users[1].protected)
    XCTAssertEqual(users[1].key, "b2")
  }

  func testSwitchSendsThePINAndReadsTheXMLToken() async throws {
    let xml = #"<?xml version="1.0"?><user id="22" uuid="b2" authToken="tok-22" authenticationToken="tok-22" title="Sam"/>"#
    let transport = FakeTransport { request in
      XCTAssertEqual(request.httpMethod, "POST")
      XCTAssertEqual(request.url?.path, "/api/home/users/22/switch")
      let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
      XCTAssertEqual(query?.first { $0.name == "pin" }?.value, "1234")
      return (201, Data(xml.utf8))
    }
    let user = PlexHomeUser(id: 22, uuid: "b2", title: "Sam", protected: true)
    let token = try await PlexHomeClient(info: testInfo, transport: transport).switchTo(user, pin: "1234", token: "owner")
    XCTAssertEqual(token, "tok-22")
  }

  func testSwitchReadsAJSONToken() {
    XCTAssertEqual(PlexHomeClient.authToken(in: Data(#"{"id":3,"authToken":"abc"}"#.utf8)), "abc")
    XCTAssertEqual(PlexHomeClient.authToken(in: Data(#"{"user":{"authenticationToken":"xyz"}}"#.utf8)), "xyz")
  }

  func testAWrongPINIsSaidPlainly() async {
    let transport = FakeTransport { _ in (401, Data()) }
    let user = PlexHomeUser(id: 22, title: "Sam", protected: true)
    do {
      _ = try await PlexHomeClient(info: testInfo, transport: transport).switchTo(user, pin: "0000", token: "owner")
      XCTFail("expected wrong PIN")
    } catch {
      XCTAssertEqual(error as? PlexHomeError, .wrongPIN)
    }
  }

  func testAddProfileCreatesTheUserThenSharesEveryLibrary() async throws {
    let transport = FakeTransport { request in
      switch (request.httpMethod, request.url?.path) {
      case ("POST", "/api/home/users"):
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "title" }?.value, "Sam")
        return (201, Data(#"<User id="77" title="Sam" restricted="1"/>"#.utf8))
      case ("GET", "/api/v2/servers/srv"):
        return (200, Data(#"{"name":"Omega","librarySections":[{"id":901,"key":1},{"id":"902","key":2}]}"#.utf8))
      case ("POST", "/api/v2/shared_servers"):
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        XCTAssertEqual(body?["machineIdentifier"] as? String, "srv")
        XCTAssertEqual(body?["librarySectionIds"] as? [Int], [901, 902])
        XCTAssertEqual(body?["invitedId"] as? Int, 77)
        return (201, Data("{}".utf8))
      default:
        XCTFail("unexpected \(request.httpMethod ?? "") \(request.url?.path ?? "")")
        return (404, Data())
      }
    }
    let id = try await PlexHomeClient(info: testInfo, transport: transport)
      .addProfile(name: " Sam ", serverID: "srv", ownerToken: "owner")
    XCTAssertEqual(id, 77)
    XCTAssertEqual(transport.requests.count, 3)
  }

  func testShareWithNoLibrariesSharesNothing() async {
    let transport = FakeTransport { request in
      XCTAssertEqual(request.httpMethod ?? "GET", "GET")
      return request.url?.path == "/api/v2/servers/srv"
        ? (200, Data(#"{"name":"Omega","librarySections":[]}"#.utf8))
        : (200, Data("<MediaContainer><Server name=\"Omega\"/></MediaContainer>".utf8))
    }
    do {
      try await PlexHomeClient(info: testInfo, transport: transport)
        .shareServer(serverID: "srv", userID: 77, ownerToken: "owner")
      XCTFail("expected noLibraries")
    } catch {
      XCTAssertEqual(error as? PlexHomeError, .noLibraries)
    }
    // v2 then v1 each read the server; neither shares.
    XCTAssertEqual(transport.requests.map(\.url?.path), ["/api/v2/servers/srv", "/api/servers/srv"])
  }

  func testShareFallsBackToV1WhenV2Is404() async throws {
    let server = #"<MediaContainer><Server name="Omega"><Section id="901" key="1"/></Server></MediaContainer>"#
    let transport = FakeTransport { request in
      switch (request.httpMethod, request.url?.path) {
      case (_, "/api/v2/servers/srv"): return (404, Data())
      case ("GET", "/api/servers/srv"): return (200, Data(server.utf8))
      case ("POST", "/api/servers/srv/shared_servers"): return (200, Data())
      default:
        XCTFail("unexpected \(request.url?.path ?? "")")
        return (404, Data())
      }
    }
    try await PlexHomeClient(info: testInfo, transport: transport)
      .shareServer(serverID: "srv", userID: 77, ownerToken: "owner")
    XCTAssertEqual(transport.requests.count, 3)
  }

  func testAttributeMatchesWholeNamesOnly() {
    let tag = #"<User uuid="u-1" id="5" authToken="t"/>"#
    XCTAssertEqual(PlexHomeClient.attribute("id", in: tag), "5")
    XCTAssertEqual(PlexHomeClient.attribute("uuid", in: tag), "u-1")
  }

  func testInitialsAndSteadyColours() {
    XCTAssertEqual(ProfileLook.initials("KP"), "KP")
    XCTAssertEqual(ProfileLook.initials("sam"), "S")
    XCTAssertEqual(ProfileLook.initials("Mary Jane"), "M")
    XCTAssertEqual(ProfileLook.initials(" "), "?")
    let look = ProfileLook()
    XCTAssertEqual(look.colourIndex(for: "abc"), look.colourIndex(for: "abc"))
    XCTAssertEqual(ProfileLook(colour: 2).colourIndex(for: "abc"), 2)
    XCTAssertTrue(ProfileLook.colours.indices.contains(look.colourIndex(for: "zzz")))
  }

  func testEachProfileKeepsItsOwnSettings() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "profile-settings-\(UUID().uuidString)"))
    let theme = "astra.appearance.appTheme"
    defaults.set("oled", forKey: theme)
    // KP -> Sam (never used): Sam starts with what was there.
    ProfileSettings.swap(from: "kp", to: "sam", defaults: defaults)
    XCTAssertEqual(defaults.string(forKey: theme), "oled")
    defaults.set("violet", forKey: theme)
    // Sam -> KP: KP's OLED comes back.
    ProfileSettings.swap(from: "sam", to: "kp", defaults: defaults)
    XCTAssertEqual(defaults.string(forKey: theme), "oled")
    // KP -> Sam: Sam's Violet comes back.
    ProfileSettings.swap(from: "kp", to: "sam", defaults: defaults)
    XCTAssertEqual(defaults.string(forKey: theme), "violet")
  }
}
