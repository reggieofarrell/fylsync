// Exact production HTTPS transport with no credentials, account API or user data.
// Only the public Drive REST discovery description is requested.
import Foundation
private typealias Object = [String:Any]
@main enum SchemaTest {
    static func main() throws {
        let endpoint = URL(string:"https://www.googleapis.com/discovery/v1/apis/drive/v2/rest")!
        var req = URLRequest(url:endpoint,timeoutInterval:15)
        req.httpMethod = "GET"
        let result = try DriveHTTP().send(req, limit: 3_000_000, cancelled: {false})
        let data = try result.checked()
        guard let api = try JSONSerialization.jsonObject(with:data) as? Object, api["name"] as? String == "drive",
              api["version"] as? String == "v2" else { throw FylSyncError("Wrong discovery schema.") }
        func object(_ parent: Object,_ path: String) throws -> Object {
            var current = parent
            for part in path.split(separator:"/") {
                guard let value = current[String(part)] as? Object else { throw FylSyncError("Missing API object " + path) }
                current = value
            }
            return current
        }
        let methods = try object(api,"resources/files/methods")
        for (name,verb) in [("list","GET"),("get","GET"),("generateIds","GET"),("insert","POST"),("update","PUT")] {
            let m = try object(methods,name)
            guard m["httpMethod"] as? String == verb else { throw FylSyncError("Method changed at " + name) }
            if verb != "GET" {
                let expectedSuffix = name == "update" ? "/{fileId}" : ""
                guard try object(m,"mediaUpload/protocols/resumable")["path"] as? String == "/resumable/upload/drive/v2/files" + expectedSuffix,
                      try object(m,"mediaUpload/protocols/simple")["path"] as? String == "/upload/drive/v2/files" + expectedSuffix else {
                    throw FylSyncError("Unexpected upload URL")
                }
            }
        }
        let file = try object(api,"schemas/File/properties")
        for name in ["title","id","parents","version","labels","sha256Checksum","headRevisionId","etag","resourceKey","driveId","fileSize","mimeType","capabilities"] {
            _ = try object(file,name)
        }
        for name in ["canAddChildren","canDownload","canListChildren","canModifyContent","canTrash","canRename","canMoveItemWithinDrive","canMoveChildrenWithinDrive"] {
            _ = try object(file,"capabilities/properties/" + name)
        }
        for name in ["permissionId","rootFolderId","user"] { _ = try object(api,"schemas/About/properties/" + name) }
        for name in ["displayName","emailAddress","picture/properties/url"] { _ = try object(api,"schemas/User/properties/" + name) }
        for name in ["items","nextPageToken","incompleteSearch"] { _ = try object(api,"schemas/FileList/properties/" + name) }
        _ = try object(file,"labels/properties/trashed")
        print("PASS – Drive API v2 public schema over HTTPS, revision",api["revision"] as? String ?? "unknown")
        print("No authentication, access to files or account activity tested.")
    }
}
