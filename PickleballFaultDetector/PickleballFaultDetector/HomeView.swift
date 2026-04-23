//
//  HomeView.swift
//  PickleballFaultDetector
//
//  Created by Cameron Yang on 4/18/26.
//

import SwiftUI

struct HomeView: View {
    var body: some View {
        VStack(spacing: 24) {
            Text("Pickleball Fault Detector")
                .font(.title2)
                .bold()
                
            // Server status — placeholder for now
            Label("Searching for server...", systemImage: "circle.fill")
                .foregroundStyle(.orange)
                
            // Start button — disabled until server connected
            Button("Start Session") { }
                .buttonStyle(.borderedProminent)
                .disabled(true)
        }
        .padding()
        .navigationTitle("Home")
    }
}
                                                                             
#Preview {
    HomeView()
}
