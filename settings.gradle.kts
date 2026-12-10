plugins {
    id("org.gradle.toolchains.foojay-resolver-convention") version "1.0.0"
}

rootProject.name = "beyla-kotlin"

include("order-api")
include("inventory-api")
