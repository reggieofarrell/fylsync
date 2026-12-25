// SPDX-License-Identifier: GPL-3.0-only
#if !FYLSYNC_TESTS
#error("Use test-folders.sh with an isolated home.")
#endif
import Foundation

private var assertions = 0
private func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
    guard try value() else { throw FylSyncError("Failed: " + label) }
    assertions += 1
}
private func reject(_ label: String, _ operation: () throws -> Void) throws {
    do { try operation() } catch { assertions += 1; return }
    throw FylSyncError("Unexpected success: " + label)
}

private typealias JSON = [String:Any]
private final class Fixture: DriveTransport {
    var query = "", key = "", cursor = ""
    var status = 200, writes = 0
    var partial = false, mismatch = false, denied = false, trashed = false
    var wrongParent = false, duplicate = false, ambiguous = false, file = false
    var name = "Sessions", parent = "home"
    var newFolder: JSON?
    func item(_ id: String, _ title: String, _ owner: String) -> JSON {
        ["id":id,"title":title,"version":"77","parents":[["id":owner]],"labels":["trashed":trashed],
         "mimeType":file ? "audio/wav" : "application/vnd.google-apps.folder",
         "owners":[["displayName":"Test Studio"]],"modifiedDate":"2026-01-01T12:00:00Z",
         "capabilities":["canListChildren":true,"canAddChildren":!denied]]
    }
    func send(_ request: URLRequest, limit: Int, cancelled: () -> Bool) throws -> DriveResponse {
        let url = request.url!
        let fields = URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems ?? []
        func param(_ name:String) -> String? { fields.first{$0.name == name}?.value }
        func json(_ data:JSON) throws -> DriveResponse {
            DriveResponse(status:200,body:try JSONSerialization.data(withJSONObject:data))
        }
        precondition(url.host == "www.googleapis.com" && url.scheme == "https")
        precondition(request.value(forHTTPHeaderField:"Authorization") == "Bearer fake")
        key = request.value(forHTTPHeaderField:"X-Goog-Drive-Resource-Keys") ?? ""
        switch url.lastPathComponent {
        case "about": return try json(["permissionId":"Account","rootFolderId":"home"])
        case "generateIds": return try json(["ids":["unique"]])
        case "files":
            precondition(param("supportsAllDrives") == "true")
            if request.httpMethod == "POST" {
                writes += 1
                let body = try JSONSerialization.jsonObject(with:request.httpBody!) as! JSON
                precondition(body["mimeType"] as? String == "application/vnd.google-apps.folder")
                precondition(body["id"] as? String == "unique")
                let id = (body["parents"] as! [[String:String]])[0]["id"]!
                newFolder = item("unique",body["title"] as! String,id)
                if ambiguous { throw DriveOffline() }
                return try json(newFolder!)
            }
            precondition(request.httpMethod == "GET" && param("includeItemsFromAllDrives") == "true")
            query = param("q")!
            cursor = param("pageToken") ?? ""
            if query.contains(" and title = ") {
                return try json(["items":duplicate ? [["id":"other"]] : [],"incompleteSearch":partial])
            }
            precondition(query.contains("mimeType = 'application/vnd.google-apps.folder'") && query.contains("trashed = false"))
            let p = wrongParent ? "other" : query.contains("'session' in parents") ? "session" : "home"
            if !cursor.isEmpty { return try json(["items":[item("more","Another",p)]]) }
            var first = item("session",name,p)
            first["resourceKey"] = "key1"
            return try json(["items":[first,item("second",name,p)],"nextPageToken":"next+&3","incompleteSearch":partial])
        case "home": return try json(item("home","My Drive","none"))
        case "unique": return try json(newFolder!)
        default:
            if status != 200 { return DriveResponse(status:status,body:Data()) }
            let id = url.lastPathComponent
            var result = item(mismatch ? "other" : id,name,parent)
            if id == "sharedRoot" { result["driveId"] = id }
            return try json(result)
        }
    }
}

private final class FakeBrowser: FolderBrowsing {
    let first = DriveChoice(id:"a",name:"Afterglow",canCreate:true)
    let second = DriveChoice(id:"b",name:"Beat")
    func resolve(_ link:String) throws -> DriveChoice {
        if link == "slow" { Thread.sleep(forTimeInterval:0.08); return first }
        if link == "gone" { throw FolderProblem.missing }
        return try DriveFolder(link).id == "a" ? first : second
    }
    func list(_ location:FolderLocation, page:String?) throws -> FolderPage {
        if location.search == "slow" { Thread.sleep(forTimeInterval:0.08) }
        if !location.search.isEmpty { return FolderPage(items:location.search == "B" ? [second] : []) }
        if let row = location.current { return FolderPage(items:[],parent:row) }
        return FolderPage(items:page == nil ? [first] : [first,second], more:"1",parent:first)
    }
    func create(_ name:String,in location:FolderLocation) throws -> DriveChoice {
        DriveChoice(id:"new",name:name,canCreate:true)
    }
}

@main @MainActor enum FolderTests {
    static func settle(_ active: () -> Bool) async throws {
        for _ in 0..<1000 {
            if !active() { return }
            try await Task.sleep(nanoseconds:2_000_000)
        }
        throw FylSyncError("Async lookup did not finish")
    }
    static func api() throws {
        let fake = Fixture(), home = FolderLocation()
        let client = try GoogleDrive.Navigator(transport:fake,access:{"fake"})
        let page = try client.list(home,page:nil)
        try check(page.items.count == 2 && page.items[0].id != page.items[1].id,"same names, separate IDs")
        try check(page.items.first?.owner == "Test Studio" && page.parent?.canCreate == true,"owner and root")
        try check(fake.query.contains("'home' in parents"),"my drive")
        _ = try client.list(home,page:page.more)
        try check(fake.cursor == "next+&3","encoded page token")
        _ = try client.list(FolderLocation(section:.shared),page:nil)
        try check(fake.query.contains("sharedWithMe") && !fake.query.contains(" in parents"),"shared")
        _ = try client.list(FolderLocation(section:.starred),page:nil)
        try check(fake.query.contains("starred = true"),"starred")
        _ = try client.list(FolderLocation(search:"O'Neil + A\\B"),page:nil)
        try check(fake.query.hasSuffix("title contains 'O\\'Neil + A\\\\B'"),"escaped search")
        let sub = FolderLocation(trail:[page.items[0]])
        _ = try client.list(sub,page:nil)
        try check(fake.key == "session/key1" && fake.query.contains("'session' in parents"),"nested and keyed")
        let link = "https://drive.google.com/drive/u/1/folders/session?usp=sharing&resourcekey=key1"
        try check(try client.resolve(link).link == "https://drive.google.com/drive/folders/session?resourcekey=key1","canonical URL")
        try check(driveFolderURL(link)?.host == "drive.google.com" && driveFolderURL("session")?.lastPathComponent == "session","open by ID or URL")
        for bad in ["root","home","sharedRoot","https://drive.google.com.evil.org/drive/folders/session",
                    "file:///etc", "https://drive.google.com/file/d/id", "https://drive.google.com/drive/folders/a?resourcekey=%0A"] {
            try reject("invalid choice") { _ = try client.resolve(bad) }
        }
        fake.name = "Renamed"
        fake.parent = "other"
        try check(try client.resolve(link).name == "Renamed","renamed and moved project")
        try reject("parent renamed before create") { _ = try client.create("New",in:sub) }
        fake.name = "Sessions"
        for code in [401,403,404,429,500] {
            fake.status = code
            try reject("status") { _ = try client.resolve(link) }
        }
        fake.status = 200
        fake.file = true
        try reject("regular file") { _ = try client.resolve(link) }
        fake.file = false
        fake.trashed = true
        try reject("trash") { _ = try client.resolve(link) }
        fake.trashed = false
        fake.mismatch = true
        try reject("ID swap") { _ = try client.resolve(link) }
        fake.mismatch = false
        fake.wrongParent = true
        try reject("foreign folder") { _ = try client.list(home,page:nil) }
        fake.wrongParent = false
        fake.partial = true
        try reject("incomplete listing") { _ = try client.list(home,page:nil) }
        try reject("partial collision check") { _ = try client.create("Session",in:home) }
        fake.partial = false
        fake.denied = true
        try reject("read only") { _ = try client.create("Session",in:home) }
        fake.denied = false
        fake.duplicate = true
        try reject("duplicate") { _ = try client.create("Session",in:home) }
        fake.duplicate = false
        for bad in ["", ".", "..", "../Mix", "A/B", "bad:name", "a\nb"] {
            try reject("unsafe folder") { _ = try client.create(bad,in:home) }
        }
        try reject("virtual location") { _ = try client.create("New",in:FolderLocation(section:.shared)) }
        try check(fake.writes == 0,"no writes until confirmed")
        let created = try client.create(" O'Neil ",in:sub)
        try check(created.id == "unique" && created.name == "O'Neil" && fake.writes == 1,"verified create")
        fake.ambiguous = true
        try reject("lost create reply") { _ = try client.create("New",in:home) }
        try check(fake.writes == 2,"one write per attempt")
        try reject("cancel") { _ = try GoogleDrive.Navigator(transport:fake,access:{"fake"},cancelled:{true}) }
    }
    static func picker() async throws {
        let stub = FakeBrowser()
        let picker = FolderBrowser(factory:{_ in stub})
        func wait() async throws { try await settle { picker.busy } }
        picker.load(FolderLocation())
        try await wait()
        try check(picker.rows == [stub.first] && picker.writable && picker.choice == nil,"home")
        picker.load(picker.location,append:true)
        try await wait()
        try check(picker.rows.count == 2 && picker.more == nil && picker.error != nil,"repeated cursor + IDs")
        picker.enter(stub.first)
        try await wait()
        try check(picker.rows.isEmpty && picker.choice == stub.first,"select current empty folder")
        picker.create("Demo")
        try await wait()
        try check(picker.choice?.name == "Demo" && picker.rows.count == 1,"created selected")
        picker.back(to:0)
        try await wait()
        try check(picker.location.trail.isEmpty,"back")
        picker.search("slow")
        try await Task.sleep(nanoseconds:10_000_000)
        picker.search("B")
        try await wait()
        try check(picker.rows == [stub.second] && !picker.writable,"stale search suppressed")
        picker.check("a",delay:0.12)
        picker.check("b")
        try await wait()
        try await Task.sleep(nanoseconds:160_000_000)
        try check(picker.verifiedInput == "b" && picker.checked == stub.second,"edited paste")
        picker.check("gone")
        try await wait()
        try check(picker.error != nil && picker.checked == nil,"bad access")
        picker.check("slow")
        picker.stop()
        try await Task.sleep(nanoseconds:100_000_000)
        try check(!picker.busy && picker.verifiedInput == nil,"cancel")
        picker.check("bad url")
        try check(picker.error != nil && !picker.busy,"invalid input")
        picker.check("slow")
        picker.useAccount(FylSyncModel.fixture.id)
        try await Task.sleep(nanoseconds:150_000_000)
        try check(picker.checked == nil && picker.verifiedInput == nil && picker.rows.isEmpty &&
                  picker.choice == nil && !picker.busy && picker.error == nil,"account change discards previous browser results")
    }
    static func migration() async throws {
        let dir = SyncService.home
        precondition(dir.deletingLastPathComponent().lastPathComponent.hasPrefix("FylSync-folders-"))
        let model = FylSyncModel(demo:false)
        let a = Job(name:"Custom name",local:"/tmp/a",remote:"https://drive.google.com/drive/folders/a?resourcekey=secret",isDrive:true,driveAccountID:FylSyncModel.fixture.id)
        let b = Job(name:"Other",local:"/tmp/b",remote:"b",isDrive:true,driveAccountID:FylSyncModel.fixture.id)
        model.addOrRename(a)
        model.addOrRename(b)
        let lib = dir.appendingPathComponent("library.json")
        let old = try Data(contentsOf:lib)
        let baseline = dir.appendingPathComponent(a.id.uuidString + ".state.json")
        try Data([1,2,3]).write(to:baseline)
        let fresh = FylSyncModel(demo:false)
        try check(fresh.job == a && !fresh.endpointName(a).contains("secret"),"old pair without cached name")
        fresh.simulateFolders { link,_ in
            let id = try DriveFolder(link).id
            return DriveChoice(id:id,name:"Studio")
        }
        fresh.select(a.id)
        try await settle { fresh.checkingFolder }
        try check(fresh.endpointName(a) == "Studio" && fresh.job == a,"name distinct from pair label")
        let cache = dir.appendingPathComponent(a.id.uuidString+".folder.json")
        try check(try !String(contentsOf:cache,encoding:.utf8).contains("secret"),"no resource key cached")
        let restarted = FylSyncModel(demo:false)
        try check(restarted.driveTitle == "Studio","offline startup cache")
        restarted.simulateFolders { _,_ in throw DriveOffline() }
        restarted.refreshFolder()
        try await settle { restarted.checkingFolder }
        try check(restarted.driveTitle == "Studio" && restarted.folderWarning?.contains("Offline") == true && !restarted.canApply,"offline with previous name")
        restarted.simulateFolders { _,_ in throw DriveReconnectRequired() }
        restarted.refreshFolder()
        try await settle { restarted.checkingFolder }
        try check(restarted.connected && restarted.needsReconnect && !restarted.canApply,"expired sign-in retained for reconnect")
        restarted.simulateFolders { _,_ in throw FolderProblem.trashed }
        restarted.refreshFolder()
        try await settle { restarted.checkingFolder }
        try check(restarted.folderWarning?.contains("Trash") == true && !restarted.canApply,"trashed folder")
        restarted.simulateFolders { _,_ in DriveChoice(id:"a",name:"Renamed") }
        restarted.select(a.id)
        try await settle { restarted.checkingFolder }
        try check(restarted.driveTitle == "Renamed" && restarted.folderWarning == nil && !restarted.needsReconnect,"rename refresh")
        restarted.simulateFolders { link,_ in
            let id = try DriveFolder(link).id
            if id == "a" { Thread.sleep(forTimeInterval:0.08) }
            return DriveChoice(id:id,name:id == "b" ? "Second" : "Late")
        }
        restarted.refreshFolder()
        try await Task.sleep(nanoseconds:10_000_000)
        restarted.select(b.id)
        try await settle { restarted.checkingFolder }
        try check(restarted.driveTitle == "Second" && restarted.selected == b.id,"no stale result")
        restarted.simulateFolders { _,_ in DriveChoice(id:"a",name:"Wrong") }
        restarted.refreshFolder()
        try await settle { restarted.checkingFolder }
        try check(restarted.driveTitle == "Second" && restarted.folderWarning != nil,"wrong ID")
        try check(try Data(contentsOf:lib)==old && Data(contentsOf:baseline)==Data([1,2,3]),"library and baseline untouched")
        restarted.remove()
        try await settle { restarted.checkingFolder }
        try check(!FileManager.default.fileExists(atPath:dir.appendingPathComponent(b.id.uuidString+".folder.json").path),"removed pair cache")
    }
    @MainActor static func accounts() async throws {
        let first = FylSyncModel.fixture
        let second = DriveLogin(id: sha256(Data("second".utf8)), email: "two@example.org")
        let one = Job(name:"One",local:"/tmp/one",remote:"shared",isDrive:true,driveAccountID:first.id)
        let two = Job(name:"Two",local:"/tmp/two",remote:"shared",isDrive:true,driveAccountID:second.id)
        let legacy = Job(name:"Unbound",local:"/tmp/old",remote:"shared",isDrive:true)
        let model = FylSyncModel(demo:false)
        model.addOrRename(one)
        model.addOrRename(two)
        model.addOrRename(legacy)
        let restarted = FylSyncModel(demo:false)
        restarted.simulateAccounts([second,first]) { id, link, _ in
            if id == first.id { throw DriveReconnectRequired() }
            return DriveChoice(id:link,name:id == second.id ? "Second" : "Wrong")
        }
        restarted.select(one.id)
        try await settle { restarted.checkingFolder }
        try check(restarted.needsReconnect && restarted.job == one,"only first expired")
        restarted.select(two.id)
        try await settle { restarted.checkingFolder }
        try check(!restarted.needsReconnect && restarted.job == two && restarted.driveTitle == "Second","pair chooses account after restart")
        restarted.simulateAccounts([second])
        restarted.select(one.id)
        try check(!restarted.connected && !restarted.checkingFolder,"removed account pauses pair")
        restarted.bindAccount(second.id,to:one)
        try check(restarted.job == one,"no reassignment of an existing pair")
        restarted.select(legacy.id)
        try check(!restarted.connected && restarted.job == legacy,"no silent default account")
        restarted.bindAccount(second.id,to:legacy)
        try check(restarted.connected && restarted.job?.driveAccountID == second.id,"confirmed association")
        let again = FylSyncModel(demo:false)
        try check(again.jobs.last?.driveAccountID == second.id,"confirmed association survives restart")
    }

    static func main() async {
        do {
            try api()
            try await picker()
            try await migration()
            try await accounts()
            print("PASS – \(assertions) Drive folder API, picker, migration and refresh checks")
        } catch { print(error.localizedDescription); exit(1) }
    }
}
