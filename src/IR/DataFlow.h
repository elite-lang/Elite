#pragma once
#include <cstddef>
#include <deque>
#include <optional>
#include <stdexcept>
#include <vector>

namespace Elite::IR {
using FlowEdges = std::vector<std::vector<std::size_t>>;
enum class Direction { Forward, Backward };

// Input facts in propagation order (OUT for a backward problem). An absent
// fact denotes an unreachable vertex. Join must be monotone and idempotent.
// Edge transfer can discard path-specific facts before the destination join.
template<class Fact, class Transfer, class Join, class Edge>
std::vector<std::optional<Fact>> solveFlow(const FlowEdges& successors, size_t entry,
        Direction direction, Fact seed, Transfer transfer, Join join, Edge edge) {
    const auto count = successors.size();
    std::vector<std::optional<Fact>> facts(count);
    std::vector<bool> queued(count);
    std::deque<size_t> work;
    auto schedule = [&](size_t v) {
        if (!queued.at(v)) {
            queued[v] = true;
            work.push_back(v);
        }
    };
    facts.at(entry) = seed;
    schedule(entry);
    FlowEdges reverse;
    if (direction == Direction::Backward) {
        // Seed every reachable vertex with bottom, including loops without exits.
        reverse.resize(count);
        for (size_t i = 0; i < work.size(); ++i) {
            size_t v = work[i];
            for (auto next : successors[v]) {
                reverse.at(next).push_back(v);
                if (!facts[next]) {
                    facts[next] = seed;
                    schedule(next);
                }
            }
        }
    }
    const auto& edges = direction == Direction::Forward ? successors : reverse;
    while (!work.empty()) {
        auto v = work.front();
        work.pop_front();
        queued[v] = false;
        auto output = transfer(v, *facts[v]);
        for (auto next : edges[v]) {
            auto incoming = edge(v, next, output);
            auto& current = facts.at(next);
            if (current) {
                incoming = join(next, *current, incoming);
                if (incoming == *current) continue;
            }
            current = std::move(incoming);
            schedule(next);
        }
    }
    return facts;
}

template<class Fact, class Transfer, class Join>
auto solveFlow(const FlowEdges& edges, size_t entry, Direction direction,
               Fact seed, Transfer transfer, Join join) {
    return solveFlow(edges, entry, direction, seed, transfer, join,
        [](size_t, size_t, const Fact& fact) { return fact; });
}
}
