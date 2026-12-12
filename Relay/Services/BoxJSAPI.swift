//
//  BoxJSAPI.swift
//  NEBox
//

import Foundation
import Moya
import Alamofire

enum BoxJSAPI {
    // MARK: - Queries
    case getBoxData
    case queryData(key: String)
    case getVersions
    case loadGlobalBak(id: String)

    // MARK: - Mutations (dict body)
    case updateData(path: String, val: JSONValue)
    case reloadAppSub(url: String)
    case reloadAllAppSub
    case addAppSub(url: String, id: String)
    case addAppSubRaw(json: String, id: String, name: String?)
    case deleteAppSub(url: String)
    /// `timeout` (seconds) is the app's or script's `script_timeout`, as the web UI sends it.
    case runScript(url: String, timeout: Double? = nil)
    case runTxtScript(script: String)
    case saveDataKV(key: String, val: String)
    case saveGlobalBak(bak: [String: Any])
    case impGlobalBak(bak: [String: Any])
    case delGlobalBak(id: String)
    case revertGlobalBak(id: String)
    case updateGlobalBak(id: String, name: String)

    // MARK: - Array body
    case saveData(params: [SessionData])
    case useAppSession(datas: [SessionData], appId: String)
    case linkAppSession(datas: [SessionData])
}

extension BoxJSAPI: TargetType {

    var baseURL: URL {
        URL(string: NetworkProvider.expectedBoxURL ?? ApiManager.shared.baseURL) ?? URL(string: ApiManager.defaultAPIURL)!
    }

    var path: String {
        switch self {
        case .getBoxData:
            return "/query/boxdata"
        case .queryData(let key):
            let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? key
            return "/query/data/\(encoded)"
        case .getVersions:
            return "/query/versions"
        case .loadGlobalBak(let id):
            let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
            return "/query/baks/\(encoded)"
        case .updateData:
            return "/api/update"
        case .reloadAppSub, .reloadAllAppSub:
            return "/api/reloadAppSub"
        case .addAppSub:
            return "/api/addAppSub"
        case .addAppSubRaw:
            return "/api/addAppSubRaw"
        case .deleteAppSub:
            return "/api/deleteAppSub"
        case .runScript, .runTxtScript:
            return "/api/runScript"
        case .saveDataKV:
            return "/api/saveData"
        case .saveGlobalBak:
            return "/api/saveGlobalBak"
        case .impGlobalBak:
            return "/api/impGlobalBak"
        case .delGlobalBak:
            return "/api/delGlobalBak"
        case .revertGlobalBak:
            return "/api/revertGlobalBak"
        case .updateGlobalBak:
            return "/api/updateGlobalBak"
        case .saveData, .linkAppSession:
            return "/api/save"
        case .useAppSession:
            return "/api/save"
        }
    }

    var method: Moya.Method {
        switch self {
        case .getBoxData, .queryData, .getVersions, .loadGlobalBak:
            return .get
        default:
            return .post
        }
    }

    var task: Task {
        switch self {
        // GET — no parameters
        case .getBoxData, .queryData, .getVersions, .loadGlobalBak:
            return .requestPlain

        // POST — dict body
        case .updateData(let path, let val):
            return .requestParameters(parameters: ["path": path, "val": val.foundationObject], encoding: JSONEncoding.default)

        case .reloadAllAppSub:
            return .requestPlain

        case .reloadAppSub(let url):
            return .requestParameters(parameters: ["url": url], encoding: JSONEncoding.default)

        case .addAppSub(let url, let id):
            return .requestParameters(parameters: ["url": url, "enable": true, "id": id], encoding: JSONEncoding.default)

        case .addAppSubRaw(let json, let id, let name):
            var params: [String: Any] = ["json": json, "id": id]
            if let name, !name.isEmpty { params["name"] = name }
            return .requestParameters(parameters: params, encoding: JSONEncoding.default)

        case .deleteAppSub(let url):
            return .requestParameters(parameters: ["url": url], encoding: JSONEncoding.default)

        case .runScript(let url, let timeout):
            var params: [String: Any] = ["url": url, "isRemote": true]
            if let timeout { params["timeout"] = timeout }
            return .requestParameters(parameters: params, encoding: JSONEncoding.default)

        case .runTxtScript(let script):
            return .requestParameters(parameters: ["script": script], encoding: JSONEncoding.default)

        case .saveDataKV(let key, let val):
            return .requestParameters(parameters: ["key": key, "val": val], encoding: JSONEncoding.default)

        case .saveGlobalBak(let bak):
            return .requestParameters(parameters: bak, encoding: JSONEncoding.default)

        case .impGlobalBak(let bak):
            return .requestParameters(parameters: bak, encoding: JSONEncoding.default)

        case .delGlobalBak(let id):
            return .requestParameters(parameters: ["id": id], encoding: JSONEncoding.default)

        case .revertGlobalBak(let id):
            return .requestParameters(parameters: ["id": id], encoding: JSONEncoding.default)

        case .updateGlobalBak(let id, let name):
            return .requestParameters(parameters: ["id": id, "name": name], encoding: JSONEncoding.default)

        // POST — array body
        case .saveData(let params):
            return .requestCustomJSONEncodable(Self.writable(params), encoder: JSONEncoder())

        case .linkAppSession(let datas):
            return .requestCustomJSONEncodable(Self.writable(datas), encoder: JSONEncoder())

        // POST — array body + query param
        case .useAppSession(let datas, let appId):
            let bodyData = (try? JSONEncoder().encode(Self.writable(datas))) ?? Data()
            let encoded = appId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? appId
            return .requestCompositeData(bodyData: bodyData, urlParameters: ["appid": encoded])
        }
    }

    /// `/api/save` never writes a `null` value: BoxJS treats it as "delete an array
    /// element" and otherwise does nothing. An unset value is sent as "", which is what
    /// clears a key (and what the web UI sends).
    private static func writable(_ datas: [SessionData]) -> [SessionData] {
        datas.map { $0.val.isNull ? SessionData(key: $0.key, val: "") : $0 }
    }

    var headers: [String: String]? {
        switch method {
        case .post:
            return ["Content-Type": "application/json"]
        default:
            return nil
        }
    }
}
