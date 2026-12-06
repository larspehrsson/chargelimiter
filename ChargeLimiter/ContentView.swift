//
//  ContentView.swift
//  ChargeLimiter
//
//  Created by Lars Pehrsson on 28/9/2025.
//

import SwiftUI

struct ContentView: View {
    var body: some View {
        VStack {
            Image(systemName: "globe")
                .imageScale(.large)
                .foregroundStyle(.tint)
            Text("Hello, world!")
        }
        .padding()
    }
}

#if DEBUG
#Preview {
    ContentView()
}
#endif
