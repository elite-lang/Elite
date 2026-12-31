/**
* @Author: Sun Xiaofan <sxf>
* @Date:   2016-11-14
* @Email:  sunxfancy@gmail.com
* @Last modified by:   sxf
* @Last modified time: 2016-11-14
* @License: MIT License
*/

#include <memory>
#include <zeroerr.h>
#include "Elite/Model/nodes.h"

using namespace Elite;

TEST_CASE("ModelTest.Basic") {
    std::unique_ptr<FloatNode> node(FloatNode::Create("3.1415926"));
    REQUIRE(node.get() != nullptr);
    CHECK_EQ(node->getFloat(), 3.1415926f);
}
