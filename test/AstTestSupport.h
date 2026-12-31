#pragma once

#include <stdexcept>

template<class F>
bool throwsInvalidArgument(F&& operation)
{
    try {
        operation();
    } catch (const std::invalid_argument&) {
        return true;
    }
    return false;
}
