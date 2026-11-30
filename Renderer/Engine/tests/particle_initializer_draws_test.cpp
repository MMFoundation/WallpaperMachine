// Initializer draws a test can follow one by one: the random source is seeded,
// the record builds one fresh particle, and the expected numbers come from the
// same draws taken again after the same seed. Built into particle_parity_test.
#include "Utils/Random.hpp"
#include "WPParticleParser.hpp"

#include <gtest/gtest.h>
#include <nlohmann/json.hpp>

#include <cmath>
#include <cstddef>
#include <vector>

namespace wallpaper
{
namespace
{

using nlohmann::json;

/// The plain draws from [0, 1) that follow seeding the random source with `seed`, in order.
std::vector<double> DrawsAfterSeed(unsigned seed, std::size_t count) {
    Random::seed(seed);
    std::vector<double> draws(count);
    for (auto& draw : draws) draw = Random::get(0.0, 1.0);
    return draws;
}

/// One fresh particle through the initializer `fields`, with the random source seeded first.
Particle SeededParticle(const json& fields, unsigned seed, const ParticleParseContext& ctx = {}) {
    Random::seed(seed);
    const auto op = WPParticleParser::genParticleInitOp(fields, ctx);
    Particle   particle;
    op(particle, 0.0);
    return particle;
}

TEST(Initializers, RotationRandomDrawsEachAxisInTurnAndDefaultsToAnyAngleAboutZ) {
    const auto turned = SeededParticle({ { "name", "rotationrandom" } }, 11);
    auto       u      = DrawsAfterSeed(11, 3);
    EXPECT_EQ(turned.rotation.x(), 0.0f);
    EXPECT_EQ(turned.rotation.y(), 0.0f);
    EXPECT_FLOAT_EQ(turned.rotation.z(), static_cast<float>(2.0 * M_PI * u[2]));

    const auto ranged = SeededParticle(
        { { "name", "rotationrandom" }, { "min", "1 2 3" }, { "max", "2 4 7" }, { "exponent", 2 } }, 12);
    u = DrawsAfterSeed(12, 3);
    EXPECT_FLOAT_EQ(ranged.rotation.x(), static_cast<float>(1.0 + 1.0 * std::pow(u[0], 2.0)));
    EXPECT_FLOAT_EQ(ranged.rotation.y(), static_cast<float>(2.0 + 2.0 * std::pow(u[1], 2.0)));
    EXPECT_FLOAT_EQ(ranged.rotation.z(), static_cast<float>(3.0 + 4.0 * std::pow(u[2], 2.0)));
}

TEST(Initializers, AngularVelocityRandomDrawsEachAxisInTurnAndDefaultsToFiveEitherWayAboutZ) {
    const auto spinning = SeededParticle({ { "name", "angularvelocityrandom" } }, 21);
    auto       u        = DrawsAfterSeed(21, 3);
    EXPECT_EQ(spinning.angularVelocity.x(), 0.0f);
    EXPECT_EQ(spinning.angularVelocity.y(), 0.0f);
    EXPECT_FLOAT_EQ(spinning.angularVelocity.z(), static_cast<float>(-5.0 + 10.0 * u[2]));

    const auto ranged = SeededParticle({ { "name", "angularvelocityrandom" },
                                         { "min", "-1 -2 -3" },
                                         { "max", "1 2 3" },
                                         { "exponent", 3 } },
                                       22);
    u = DrawsAfterSeed(22, 3);
    EXPECT_FLOAT_EQ(ranged.angularVelocity.x(), static_cast<float>(-1.0 + 2.0 * std::pow(u[0], 3.0)));
    EXPECT_FLOAT_EQ(ranged.angularVelocity.y(), static_cast<float>(-2.0 + 4.0 * std::pow(u[1], 3.0)));
    EXPECT_FLOAT_EQ(ranged.angularVelocity.z(), static_cast<float>(-3.0 + 6.0 * std::pow(u[2], 3.0)));
}

TEST(Initializers, AlphaRandomWithoutARangeScalesTheAlphaByOneTwentiethToOne) {
    const auto faded = SeededParticle({ { "name", "alpharandom" } }, 31);
    const auto u     = DrawsAfterSeed(31, 1);
    EXPECT_FLOAT_EQ(faded.alpha, static_cast<float>(0.05 + 0.95 * u[0]));
}

TEST(Initializers, VelocityRandomDrawsEachAxisInTurnAndDefaultsByCanvas) {
    const auto pixels = SeededParticle({ { "name", "velocityrandom" } }, 41);
    auto       u      = DrawsAfterSeed(41, 3);
    EXPECT_FLOAT_EQ(pixels.velocity.x(), static_cast<float>(-32.0 + 64.0 * u[0]));
    EXPECT_FLOAT_EQ(pixels.velocity.y(), static_cast<float>(-32.0 + 64.0 * u[1]));
    EXPECT_EQ(pixels.velocity.z(), 0.0f);

    ParticleParseContext units;
    units.ortho      = false;
    const auto scene = SeededParticle({ { "name", "velocityrandom" } }, 42, units);
    u                = DrawsAfterSeed(42, 3);
    EXPECT_FLOAT_EQ(scene.velocity.x(), static_cast<float>(-1.0 + 2.0 * u[0]));
    EXPECT_FLOAT_EQ(scene.velocity.y(), static_cast<float>(-1.0 + 2.0 * u[1]));
    EXPECT_FLOAT_EQ(scene.velocity.z(), static_cast<float>(-1.0 + 2.0 * u[2]));

    const auto ranged = SeededParticle(
        { { "name", "velocityrandom" }, { "min", "1 2 3" }, { "max", "2 4 7" }, { "exponent", 2 } }, 43);
    u = DrawsAfterSeed(43, 3);
    EXPECT_FLOAT_EQ(ranged.velocity.x(), static_cast<float>(1.0 + 1.0 * std::pow(u[0], 2.0)));
    EXPECT_FLOAT_EQ(ranged.velocity.y(), static_cast<float>(2.0 + 2.0 * std::pow(u[1], 2.0)));
    EXPECT_FLOAT_EQ(ranged.velocity.z(), static_cast<float>(3.0 + 4.0 * std::pow(u[2], 2.0)));
}

} // namespace
} // namespace wallpaper
