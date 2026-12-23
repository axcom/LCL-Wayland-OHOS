#pragma once

#include <chrono>
#include <cstdint>

// Low-overhead timestamps for the Phase 0 frame profile.  All call sites are
// compiled only when LCL_WL_PROFILE is defined (CMake option, default ON for
// this development phase).
namespace wlprofile {

inline uint64_t NowUs() {
    using namespace std::chrono;
    return (uint64_t)duration_cast<microseconds>(
        steady_clock::now().time_since_epoch()).count();
}

}  // namespace wlprofile
