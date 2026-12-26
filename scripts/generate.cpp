// Test data only. The solver is entirely in main.blood.
#include <cstdint>
#include <cstdio>
#include <iostream>
#include <random>
#include <string>
#include <unordered_set>
#include <vector>

// Explicit multiply-high rejection sampling keeps the sequence independent
// of the C++ standard library's uniform_int_distribution implementation.
unsigned pick(std::mt19937& rng, unsigned bound) {
    for (;;) {
        uint64_t p = uint64_t(rng()) * bound;
        if (uint32_t(p) >= -bound % bound) return p >> 32;
    }
}

int main(int argc, char** argv) {
    if (argc != 2) return 2;
    const auto rows = std::stoull(argv[1]);
    std::vector<std::string> stations, temps;
    std::unordered_set<std::string> seen;
    std::string line;
    while (stations.size() < 10000 && std::getline(std::cin, line)) {
        auto sep = line.find(';');
        if (sep == std::string::npos || sep == 0 || sep > 100 || line[0] == '#') continue;
        auto name = line.substr(0, sep);
        if (seen.insert(name).second) stations.push_back(name + ";");
    }
    if (stations.size() != 10000) return 1;
    for (int i = -999; i <= 999; ++i) {
        char text[16];
        std::snprintf(text, sizeof text, "%.1f\n", i / 10.0);
        temps.emplace_back(text);
    }
    std::mt19937 rng(42);
    std::string block;
    for (uint64_t i = 0; i < rows; ++i) {
        block += stations[pick(rng, stations.size())];
        block += temps[pick(rng, temps.size())];
        if (block.size() >= 8388608 || i + 1 == rows) {
            if (std::fwrite(block.data(), 1, block.size(), stdout) != block.size()) return 1;
            block.clear();
        }
    }
    return std::fflush(stdout) != 0;
}
