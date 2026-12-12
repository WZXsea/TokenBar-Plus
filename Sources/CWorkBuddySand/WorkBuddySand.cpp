#include "CWorkBuddySand.h"
#include <box2d/box2d.h>

#include <algorithm>
#include <cmath>
#include <mutex>
#include <numeric>
#include <vector>

namespace {
constexpr float neck = 4.7f;
constexpr float glassFloor = 0.20f;  // Artwork y=109, above the front edge of the base.
constexpr float radius = 0.0225f;
constexpr float spacing = 0.047f;
constexpr float scale = 5.0f;  // Box2D lengths per unit of the reference scene.
constexpr float dt = 1.0f / 120.0f;
constexpr uint64_t gateCategory = 2;

int boundedCount(int n, int maximum) { return std::max(0, std::min(maximum, n)); }

float halfWidth(float y) {
    const float t = std::min(1.0f, std::max(0.0f, std::max(y - 4.9f, 4.5f - y) / 4.5f));
    return 0.155f + 3.245f * t * (2.0f - t);
}

struct Slot { float x, y, heightOrder; };

std::vector<Slot> makeSlots(bool lower) {
    std::vector<Slot> slots;
    for (int row = 0; ; ++row) {
        float y = (lower ? glassFloor + 0.024f : neck + 0.031f) + row * spacing * 0.8660254f;
        if (y >= (lower ? neck - radius : 9.4f - radius)) break;
        const float limit = halfWidth(y) - 0.044f;
        int columns = static_cast<int>(std::ceil(limit / spacing));
        for (int col = -columns; col <= columns; ++col) {
            float x = (col + (row % 2) * 0.5f) * spacing;
            if (std::abs(x) > limit) continue;
            slots.push_back({x, y, lower ? y + 0.41f * std::abs(x) : y});
        }
    }
    std::stable_sort(slots.begin(), slots.end(), [](const Slot &a, const Slot &b) {
        if (a.heightOrder != b.heightOrder) return a.heightOrder < b.heightOrder;
        return std::abs(a.x) < std::abs(b.x);
    });
    slots.resize(WBSandCapacity);
    return slots;
}

const std::vector<Slot> &slotsFor(bool lower) {
    static const auto upperSlots = makeSlots(false);
    static const auto lowerSlots = makeSlots(true);
    return lower ? lowerSlots : upperSlots;
}

float radiusFor(int id) {
    uint32_t mixed = static_cast<uint32_t>(id + 413) * 2654435761u;
    mixed = (mixed ^ (mixed >> 16)) * 2246822519u;
    return radius * (0.94f + 0.12f * (mixed >> 8) / 16777216.0f);
}

WBSandGrain grainAt(int id, float x, float y) {
    return {52.0f + x * 10.0f, 111.0f - y * 10.0f, radiusFor(id) * 10.0f, id, y < neck};
}

// Box2D uses a process-wide table to allocate and release world IDs.
std::mutex worldTable;

struct Body {
    b2BodyId id;
    b2ShapeId shape;
    bool mayPass = false;
    int deferrals = 0;
};

void makeGlass(b2WorldId world) {
    auto bodyDef = b2DefaultBodyDef();
    auto body = b2CreateBody(world, &bodyDef);
    std::vector<float> heights;
    for (int i = 0; i <= 38; ++i) heights.push_back(glassFloor + (4.5f - glassFloor) * i / 38);
    for (int i = 1; i <= 4; ++i) heights.push_back(4.5f + 0.1f * i);
    for (int i = 1; i <= 38; ++i) heights.push_back(4.9f + 4.5f * i / 38);
    std::vector<b2Vec2> points;
    for (float y : heights) points.push_back({-halfWidth(y) * scale, y * scale});
    for (auto it = heights.rbegin(); it != heights.rend(); ++it)
        points.push_back({halfWidth(*it) * scale, *it * scale});
    auto surface = b2DefaultSurfaceMaterial();
    surface.friction = 0.2f;
    auto wall = b2DefaultChainDef();
    wall.points = points.data();
    wall.pointCount = static_cast<int>(points.size());
    wall.materials = &surface;
    wall.materialCount = 1;
    wall.isLoop = true;
    b2CreateChain(body, &wall);

    auto gate = b2DefaultShapeDef();
    gate.material = surface;
    gate.filter.categoryBits = gateCategory;
    auto plate = b2MakeOffsetBox(0.166f * scale, 0.04f * scale, {0, 4.666f * scale}, b2Rot_identity);
    b2CreatePolygonShape(body, &gate, &plate);
}

void allowPassage(Body &body, bool enable) {
    if (body.mayPass == enable) return;
    auto filter = b2Shape_GetFilter(body.shape);
    if (enable) filter.maskBits &= ~gateCategory;
    else filter.maskBits |= gateCategory;
    b2Shape_SetFilter(body.shape, filter);
    body.mayPass = enable;
}
}  // namespace

struct WBSandWorld {
    b2WorldId physics;
    std::vector<Body> bodies;
    std::vector<int> candidates;
    std::vector<WBSandGrain> grains;
    int lower = 0;
    int target = 0;
    float tapDirection = -1;
    float liftCooldown = 0;
    float timeLeft = 0;
    float settleLeft = 0;
    float carry = 0;
    float stalled = 0;
};

int32_t WBSandStaticGrains(int32_t upperCount, int32_t lowerCount, WBSandGrain *out, int32_t capacity) {
    const int upper = boundedCount(upperCount, WBSandCapacity);
    const int total = upper + boundedCount(lowerCount, WBSandCapacity - upper);
    if (!out) return total;
    const int count = boundedCount(capacity, total);
    for (int id = 0; id < count; ++id) {
        const bool lower = id >= upper;
        const Slot &p = slotsFor(lower)[lower ? id - upper : id];
        out[id] = grainAt(id, p.x, p.y);
    }
    return count;
}

WBSandWorld *WBSandCreate(int32_t upperCount, int32_t lowerCount) {
    auto *world = new WBSandWorld;
    const int total = WBSandStaticGrains(upperCount, lowerCount, nullptr, 0);
    world->grains.resize(total);
    WBSandStaticGrains(upperCount, lowerCount, world->grains.data(), total);
    world->lower = world->target = total - boundedCount(upperCount, WBSandCapacity);
    world->bodies.reserve(total);
    auto options = b2DefaultWorldDef();
    options.gravity = {0, -35 * scale};
    options.workerCount = 1;
    options.contactHertz = 240;
    options.contactDampingRatio = 1.5f;
    options.contactSpeed = 30;
    {
        std::lock_guard<std::mutex> lock(worldTable);
        world->physics = b2CreateWorld(&options);
    }
    makeGlass(world->physics);
    auto dynamic = b2DefaultBodyDef();
    dynamic.type = b2_dynamicBody;
    auto shape = b2DefaultShapeDef();
    shape.material.friction = 0.32f;
    shape.material.rollingResistance = 0.045f;
    shape.material.restitution = 0.01f;
    for (const auto &grain : world->grains) {
        dynamic.position = {(grain.x - 52) * (scale / 10), (111 - grain.y) * (scale / 10)};
        auto body = b2CreateBody(world->physics, &dynamic);
        b2Circle circle = {{0, 0}, grain.radius * (scale / 10)};
        world->bodies.push_back({body, b2CreateCircleShape(body, &shape, &circle), false});
    }
    return world;
}

void WBSandDestroy(WBSandWorld *world) {
    if (!world) return;
    {
        std::lock_guard<std::mutex> lock(worldTable);
        b2DestroyWorld(world->physics);
    }
    delete world;
}

int32_t WBSandCopyGrains(const WBSandWorld *world, WBSandGrain *out, int32_t capacity) {
    if (!world) return 0;
    const int total = static_cast<int>(world->grains.size());
    if (!out) return total;
    const int count = boundedCount(capacity, total);
    std::copy_n(world->grains.begin(), count, out);
    return count;
}

void WBSandTap(WBSandWorld *world) {
    if (!world || world->bodies.empty()) return;
    world->tapDirection = -world->tapDirection;
    const bool lift = world->liftCooldown <= 0;
    if (lift) world->liftCooldown = 0.28f; // One hop at the current gravity.
    world->settleLeft = std::max(world->settleLeft, 1.15f);
    world->timeLeft = std::max(world->timeLeft, 1.15f);
    for (const auto &grain : world->grains) {
        const auto body = world->bodies[grain.id].id;
        auto velocity = b2Body_GetLinearVelocity(body);
        // Leave the falling stream alone. Rapid taps reverse the sideways kick
        // while the previous hop finishes under gravity.
        if (grain.isLower && (grain.y < 70 || velocity.y < -5 * scale)) continue;
        // The bed moves less near its base. Finer grains lift a little higher.
        const float baseY = 111 - 10 * (grain.isLower ? glassFloor : neck);
        const float height = baseY - grain.y;
        const float strength = std::min(1.0f, 0.45f + height / (grain.isLower ? 8.0f : 40.0f));
        velocity.x = world->tapDirection * 1.4f * strength * scale;
        if (lift) {
            const float tilt = world->tapDirection * (grain.x - 52) * 0.035f;
            velocity.y = (4.0f + tilt) * strength * scale * (10 * radius / grain.radius);
        }
        b2Body_SetLinearVelocity(body, velocity);
    }
}

void WBSandFinish(WBSandWorld *world) {
    if (!world || world->timeLeft <= 0) return;
    // Keep the vertical order of source colours when an interrupted or very large transfer is reconciled.
    std::vector<int> order(world->grains.size());
    std::iota(order.begin(), order.end(), 0);
    std::stable_sort(order.begin(), order.end(), [&](int a, int b) {
        return world->grains[a].y > world->grains[b].y;
    });
    for (int index = 0; index < static_cast<int>(order.size()); ++index) {
        int id = order[index];
        bool lower = index < world->target;
        const auto &slot = slotsFor(lower)[lower ? index : index - world->target];
        auto &body = world->bodies[id];
        allowPassage(body, false);
        b2Body_SetTransform(body.id, {slot.x * scale, slot.y * scale}, b2Rot_identity);
        b2Body_SetLinearVelocity(body.id, {0, 0});
        b2Body_SetAngularVelocity(body.id, 0);
        world->grains[id] = grainAt(id, slot.x, slot.y);
    }
    world->lower = world->target;
    world->timeLeft = world->settleLeft = world->liftCooldown = world->carry = 0;
}

void WBSandSetTargetLower(WBSandWorld *world, int32_t lowerCount) {
    if (!world) return;
    const int target = boundedCount(lowerCount, static_cast<int>(world->grains.size()));
    if (target == world->target) return;
    const bool targetDecreased = target < world->target;
    world->target = target;
    // The measured reference scene discharges roughly 300 grains per second.
    // Leave headroom for the final few grains and for a dense, slowly moving bed.
    world->timeLeft = std::min(25.0f, 3.0f + std::max(0, target - world->lower) / 210.0f);
    world->stalled = 0;
    world->settleLeft = 0.95f;
    if (targetDecreased && target <= world->lower) {
        WBSandFinish(world);
        return;
    }
    for (size_t i = 0; i < world->bodies.size(); ++i) {
        auto &body = world->bodies[i];
        if (targetDecreased && !world->grains[i].isLower) allowPassage(body, false);
        b2Body_SetAwake(body.id, true);
    }
}

namespace {
void admitAtGate(WBSandWorld &world) {
    // Reserve each remaining quota slot before its grain touches the gate. This also
    // accounts for several grains arriving side by side during a single solver step.
    int openings = world.target - world.lower;
    if (openings <= 0) return;
    auto &candidates = world.candidates;
    candidates.clear();
    for (size_t i = 0; i < world.grains.size(); ++i) {
        const auto &g = world.grains[i];
        if (g.isLower) continue;
        auto &body = world.bodies[i];
        if (body.mayPass && world.stalled >= 0.25f) {
            // A reserved grain can be held behind its neighbours. Offer that
            // quota slot to a grain resting directly on the physical shutter.
            allowPassage(body, false);
            ++body.deferrals;
        }
        if (body.mayPass) --openings;
        else if (g.y >= 61.0f) candidates.push_back(static_cast<int>(i));
    }
    if (world.stalled >= 0.25f) world.stalled = 0;
    if (openings <= 0) return;
    if (openings < static_cast<int>(candidates.size())) {
        auto priority = [&](int i) {
            const auto &g = world.grains[i];
            return 64.0f - g.y + 0.45f * std::abs(g.x - 52) + world.bodies[i].deferrals;
        };
        std::partial_sort(candidates.begin(), candidates.begin() + openings, candidates.end(),
            [&](int a, int b) { return priority(a) < priority(b); });
        candidates.resize(openings);
    }
    for (int id : candidates) allowPassage(world.bodies[id], true);
}
}  // namespace

bool WBSandStep(WBSandWorld *world, float seconds) {
    if (!world || world->timeLeft <= 0) return false;
    if (!std::isfinite(seconds) || seconds <= 0) return true;
    world->carry += std::min(seconds, 0.1f);
    while (world->carry >= dt && world->timeLeft > 0) {
        world->carry -= dt;
        admitAtGate(*world);
        b2World_Step(world->physics, dt, 8);
        world->liftCooldown -= dt;
        const int previousLower = world->lower;
        world->lower = 0;
        for (size_t id = 0; id < world->bodies.size(); ++id) {
            const auto pos = b2Body_GetPosition(world->bodies[id].id);
            auto &g = world->grains[id];
            g.x = 52 + pos.x * (10 / scale);
            g.y = 111 - pos.y * (10 / scale);
            g.isLower = pos.y < neck * scale;
            world->lower += g.isLower;
        }
        world->stalled = previousLower == world->lower ? world->stalled + dt : 0;
        if (world->lower == world->target) {
            world->settleLeft -= dt;
            world->timeLeft = std::max(world->timeLeft, world->settleLeft + dt);
            if (world->settleLeft <= 0) {
                world->timeLeft = world->carry = 0;
                break;
            }
        }
        if (world->timeLeft <= dt) {
            WBSandFinish(world);
            break;
        }
        world->timeLeft -= dt;
    }
    return world->timeLeft > 0;
}
