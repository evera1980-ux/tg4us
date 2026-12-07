import SwiftUI

struct ModelBannerView: View {
    let banner: ModelCallBanner

    private var tintColor: Color {
        if banner.fallbackFromModel != nil {
            return .orange
        }
        return banner.isRunning ? .blue : .green
    }

    var body: some View {
        HStack(spacing: 8) {
            if banner.isRunning {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: banner.fallbackFromModel != nil ? "arrow.triangle.2.circlepath.circle.fill" : "cpu")
                    .foregroundStyle(tintColor)
            }

            Text(banner.displayText)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)

            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tintColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}
