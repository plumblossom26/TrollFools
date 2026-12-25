//
//  DisclaimerView.swift
//  TrollFools
//
//  Created by 82Flex on 3/13/25.
//

import SwiftUI

struct DisclaimerView: View {
    @Binding var isDisclaimerHidden: Bool

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("""
                        本开源软件仅用于 iOS 逆向工程技术交流与学习目的，严禁任何非法或商业用途。用户在使用过程中应严格遵守所在地法律法规，因滥用造成的任何法律责任均与开发者/发布者无关。开发者不对软件功能的完整性、适用性及使用后果承担责任，亦不鼓励任何违反服务条款或侵害知识产权的行为。
                        """)

                        Text("""
                        This open-source software is provided solely for educational and technical exchange purposes in iOS reverse engineering studies. Any illegal or commercial use is strictly prohibited. Users must comply with all applicable local laws and regulations. The developer/publisher shall not be held liable for any legal consequences arising from misuse. No warranties are provided regarding the software’s completeness, fitness for purpose, or consequences of use. The developer does not endorse any actions that violate service terms or infringe intellectual property rights.
                        """)
                    }
                    .padding()
                    .font(.body)
                }

                Divider()

                HStack(spacing: 12) {
                    Button {
                        exit(EXIT_SUCCESS)
                    } label: {
                        VStack(spacing: 2) {
                            Text("退出")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Text("Exit")
                                .font(.caption2)
                        }
                        .foregroundColor(.red)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.red.opacity(0.12))
                        )
                    }

                    Button {
                        isDisclaimerHidden = true
                    } label: {
                        VStack(spacing: 2) {
                            Text("我已阅读并同意")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Text("I Have Read and Agree")
                                .font(.caption2)
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.accentColor)
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color(UIColor.systemBackground))
            }
            .navigationTitle("免责声明 / Disclaimer")
            .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
}
