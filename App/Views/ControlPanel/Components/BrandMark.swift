import SwiftUI

/// The logo of a website a link opens, from Simple Icons (`ThirdParty/simple-icons`). The image sets
/// carry the colours the brands allow on a light and a dark surface, so a logo never takes the
/// accent or text colour of its button.
enum BrandMark: String, CaseIterable {
  case discord = "BrandDiscord"
  case gitHub = "BrandGitHub"
  case openCollective = "BrandOpenCollective"
  case pixiv = "BrandPixiv"
  case steam = "BrandSteam"
}

extension Label where Title == Text, Icon == Image {
  /// A link's words behind the logo of the website it opens. VoiceOver reads only the words.
  init(_ title: LocalizedStringKey, brand: BrandMark) {
    self.init {
      Text(title)
    } icon: {
      Image(decorative: brand.rawValue)
    }
  }
}
