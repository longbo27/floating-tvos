import Foundation
import XCTest
@testable import BiliCore

final class CatalogTests: XCTestCase {
    private func makeCatalog() -> Catalog {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CatalogFixture.self]
        return Catalog(session: URLSession(configuration: config))
    }

    func testPopularDropsRestrictedDuplicateAndMalformedCards() async throws {
        let api = makeCatalog()
        let posts = try await api.popular(page: 1)
        XCTAssertEqual(posts.count, 1)
        let video = try XCTUnwrap(posts.first)
        XCTAssertEqual(video.bvid, "BV1AbCdEfG23")
        XCTAssertEqual(video.title, "夜空")
        XCTAssertEqual(video.category, "科学")
        XCTAssertEqual(video.author, "小王")
        XCTAssertEqual(video.cover?.absoluteString, "https://i0.hdslb.com/bfs/a.jpg")
        XCTAssertEqual(video.views, 36_000)
        XCTAssertEqual(video.duration, 100)
        XCTAssertEqual(video.cid, 44_756_894_759)
        let detail = try await api.detail(bvid: video.bvid)
        XCTAssertEqual(detail.video, video)
        XCTAssertEqual(detail.pages.map(\.cid), [44_756_894_759, 44_756_894_760])
        XCTAssertEqual(detail.pages.map(\.title), ["序幕", "第 2 集"])
    }

    func testSearchNormalizesMarkupDurationsAndResolvesCID() async throws {
        let api = makeCatalog()
        let posts = try await api.search(" C++ & Swift ", page: 2)
        XCTAssertEqual(posts.count, 2)
        let video = try XCTUnwrap(posts.first)
        XCTAssertEqual(video.title, "C++ & Swift")
        XCTAssertEqual(video.summary, "第一节")
        XCTAssertEqual(video.author, "小李")
        XCTAssertEqual(video.category, "编程")
        XCTAssertEqual(video.cover?.scheme, "https")
        XCTAssertEqual(video.views, 456)
        XCTAssertEqual(posts.map(\.duration), [5_400, 3_723])
        XCTAssertNil(video.cid)
        let detail = try await makeCatalog().detail(for: video)
        XCTAssertEqual(detail.video.cid, 44_756_894_759)
        XCTAssertEqual(detail.video.title, video.title)
        XCTAssertEqual(detail.pages.first?.title, "序幕")
    }

    func testBVLinkNeedsNoPriorMetadataAndDoesNotFollowPastedURL() async throws {
        let api = makeCatalog()
        let link = "【分享】https://www.bilibili.com/video/bv1AbCdEfG23/?tracking=xyz"
        let videos = try await api.search(link, page: 1)
        let video = try XCTUnwrap(videos.first)
        XCTAssertEqual(video.bvid, "BV1AbCdEfG23")
        XCTAssertEqual(video.title, "序幕")
        XCTAssertEqual(video.duration, 100)
        XCTAssertEqual(video.cover?.host, "i1.hdslb.com")
        XCTAssertEqual(video.cid, 44_756_894_759)
        let more = try await api.search(link, page: 2)
        XCTAssertTrue(more.isEmpty)
        XCTAssertNil(Catalog.bvid(in: "BV1AbCdEfG23other"))
    }

    func testErrorsAreDistinctFromEmptyResults() async throws {
        let api = makeCatalog()
        let empty = try await api.search("empty", page: 1)
        XCTAssertTrue(empty.isEmpty)
        let cases: [(String, CatalogError)] = [
            ("limited", .rateLimited), ("blocked", .rateLimited),
            ("missing", .unavailable), ("malformed", .invalidResponse)
        ]
        for (keyword, expected) in cases {
            do {
                _ = try await api.search(keyword, page: 1)
                XCTFail("Expected error for \(keyword)")
            } catch {
                XCTAssertEqual(error as? CatalogError, expected)
            }
        }
    }
}

private final class CatalogFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "api.bilibili.com")
        let (code, json) = response(for: url)
        let http = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func response(for url: URL) -> (Int, String) {
        switch url.path {
        case "/x/web-interface/popular":
            return (200, #"""
            {"code":0,"data":{"list":[
              {"bvid":"BV1AbCdEfG23","title":"夜空","tname":"科学","owner":{"name":"小王"},
               "pic":"http://i0.hdslb.com/bfs/a.jpg","stat":{"view":36000},"duration":100,"cid":44756894759},
              {"bvid":"BV1AbCdEfG23","title":"重复"},
              {"bvid":"BV1AbCdEfG24","title":"付费","rights":{"ugc_pay":1}},
              {"bvid":"BV1AbCdEfG25","title":"跳转","redirect_url":"https://www.bilibili.com/bangumi/"},
              {"bvid":"BV1AbCdEfG26","title":"失效","state":-1},
              {"bvid":12,"title":null},{}
            ]}}
            """#)
        case "/x/player/pagelist":
            XCTAssertEqual(url.query, "bvid=BV1AbCdEfG23")
            return (200, #"""
            {"code":0,"data":[
              {"cid":44756894759,"part":"序幕","duration":40,"first_frame":"//i1.hdslb.com/frame.jpg"},
              {"cid":44756894759,"part":"重复"},{"cid":0},
              {"cid":44756894760,"duration":60}
            ]}
            """#)
        case "/x/web-interface/search/type":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            switch items?.first(where: { $0.name == "keyword" })?.value {
            case "C++ & Swift":
                XCTAssertTrue(url.absoluteString.contains("%2B%2B"))
                XCTAssertTrue(url.absoluteString.contains("page=2"))
                return (200, #"""
                {"code":0,"data":{"result":[
                  {"bvid":"BV1AbCdEfG23","title":"<em class=\"keyword\">C++</em> &amp; Swift",
                   "typename":"编程","pic":"//i0.hdslb.com/bfs/a.jpg","author":"小李",
                   "duration":"90:00","description":"第一节","play":456},
                  {"bvid":"BV1AbCdEfG24","title":"第二节","duration":"1:02:03"},
                  {"bvid":"BV1AbCdEfG25","title":"付费","badgepay":true},
                  {"bvid":"BV1AbCdEfG26","title":"充电","is_charge_video":1}
                ]}}
                """#)
            case "empty": return (200, #"{"code":0,"data":{"numResults":0}}"#)
            case "limited": return (200, #"{"code":-352,"data":"restricted"}"#)
            case "blocked": return (412, "<html></html>")
            case "missing": return (200, #"{"code":-404}"#)
            case "malformed": return (200, #"{"code":0,"data":{}}"#)
            default: break
            }
        default: break
        }
        XCTFail("Unexpected request: \(url)")
        return (500, "")
    }
}
