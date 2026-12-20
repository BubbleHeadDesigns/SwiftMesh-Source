//
//  SwiftMeshWidgetsBundle.swift
//  SwiftMeshWidgets
//

import WidgetKit
import SwiftUI

@main
struct SwiftMeshWidgetsBundle: WidgetBundle {
    var body: some Widget {
        MeshStatusWidget()
        MeshStatusLiveActivity()
    }
}
