import Foundation

/// Pages on the website and public GitHub issue tracker, in the language the app is shown in.
enum WebsiteLink {
    case home, help, support, githubIssues, githubFeedback

    var url: URL {
        switch self {
        case .githubIssues:
            return URL(string: "https://github.com/qsw745/volisle/issues")!
        case .githubFeedback:
            return URL(string: "https://github.com/qsw745/volisle/issues/new/choose")!
        case .home, .help, .support:
            let language = Bundle.main.preferredLocalizations.first == "en" ? "en/" : ""
            let page = switch self {
            case .home: ""
            case .help: "help/"
            case .support: "support/"
            default: ""
            }
            return URL(string: "https://qisw.top/volisle/\(language)\(page)")!
        }
    }
}
