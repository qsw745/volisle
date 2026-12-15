import Foundation

/// Pages on the website, in the language the app is shown in.
enum WebsiteLink {
    case home, help, support

    var url: URL {
        let language = Bundle.main.preferredLocalizations.first == "en" ? "en/" : ""
        let page = switch self {
        case .home: ""
        case .help: "help/"
        case .support: "support/"
        }
        return URL(string: "https://qisw.top/volisle/\(language)\(page)")!
    }
}
