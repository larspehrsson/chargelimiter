#!/bin/bash
# Comprehensive cleanup script for ChargeLimiter
# This script removes all installed components, build artifacts, and system services

set -e  # Exit on any error

cd "$(dirname "$0")"

echo "🧹 Starting comprehensive cleanup of ChargeLimiter..."

# Function to check if running as root
check_sudo() {
    if [[ $EUID -eq 0 ]]; then
        echo "❌ This script should not be run as root. Please run as a regular user."
        exit 1
    fi
}

# Function to safely remove files/directories
safe_remove() {
    local path="$1"
    if [[ -e "$path" ]]; then
        echo "  Removing: $path"
        sudo rm -rf "$path"
    else
        echo "  Not found: $path"
    fi
}

# Function to safely unlink packages
safe_unlink() {
    local pkg_id="$1"
    if pkgutil --pkg-info "$pkg_id" >/dev/null 2>&1; then
        echo "  Unlinking package: $pkg_id"
        sudo pkgutil --unlink "$pkg_id"
    else
        echo "  Package not found: $pkg_id"
    fi
}

# Check if we have sudo access
if ! sudo -n true 2>/dev/null; then
    echo "🔐 This script requires sudo access. You may be prompted for your password."
fi

check_sudo

echo "📋 Step 1: Stopping and removing system services..."

# Stop and remove the privileged helper service
echo "  Stopping privileged helper service..."
if launchctl print system/com.lars.ChargeLimiter.PrivilegedHelper >/dev/null 2>&1; then
    sudo launchctl bootout system/com.lars.ChargeLimiter.PrivilegedHelper || true
    echo "  ✅ Service stopped"
else
    echo "  ℹ️  Service not running"
fi

# Kill any running helper processes
echo "  Killing any running helper processes..."
sudo killall com.lars.ChargeLimiter.PrivilegedHelper 2>/dev/null || true

echo "📋 Step 2: Removing system files..."

# Remove LaunchDaemon plist
safe_remove "/Library/LaunchDaemons/com.lars.ChargeLimiter.PrivilegedHelper.plist"

# Remove privileged helper executable
safe_remove "/Library/PrivilegedHelperTools/com.lars.ChargeLimiter.PrivilegedHelper"

# Remove application from /Applications
safe_remove "/Applications/ChargeLimiter.app"

echo "📋 Step 3: Removing package database entries..."

# Unlink packages from package database
safe_unlink "com.lars.ChargeLimiter.pkg.app"
safe_unlink "com.lars.ChargeLimiter.pkg.helper"

echo "📋 Step 4: Cleaning build artifacts..."

# Fix permissions on build directories before removal
if [[ -d "build" ]]; then
    echo "  Fixing permissions on build directory..."
    sudo chown -R $(whoami) build/ 2>/dev/null || true
    echo "  Removing build directory..."
    rm -rf build
    echo "  ✅ Build directory removed"
else
    echo "  ℹ️  Build directory not found"
fi

if [[ -d "dist" ]]; then
    echo "  Removing dist directory..."
    rm -rf dist
fi

if [[ -d "build_out" ]]; then
    echo "  Removing build_out directory..."
    rm -rf build_out
    echo "  ✅ Build_out directory removed"
else
    echo "  ℹ️  Build_out directory not found"
fi

echo "📋 Step 5: Cleaning temporary files..."

# Remove any temporary package files
safe_remove "/tmp/app_expanded"
safe_remove "/tmp/helper_expanded"

# Remove any Xcode derived data
if [[ -d "$HOME/Library/Developer/Xcode/DerivedData" ]]; then
    echo "  Cleaning Xcode derived data..."
    find "$HOME/Library/Developer/Xcode/DerivedData" -name "*ChargeLimiter*" -type d -exec rm -rf {} + 2>/dev/null || true
    echo "  ✅ Xcode derived data cleaned"
fi

echo "📋 Step 6: Verifying cleanup..."

# Check if any components are still installed
echo "  Verifying system cleanup..."

if [[ -e "/Library/LaunchDaemons/com.lars.ChargeLimiter.PrivilegedHelper.plist" ]]; then
    echo "  ⚠️  Warning: LaunchDaemon plist still exists"
else
    echo "  ✅ LaunchDaemon plist removed"
fi

if [[ -e "/Library/PrivilegedHelperTools/com.lars.ChargeLimiter.PrivilegedHelper" ]]; then
    echo "  ⚠️  Warning: Privileged helper still exists"
else
    echo "  ✅ Privileged helper removed"
fi

if [[ -e "/Applications/ChargeLimiter.app" ]]; then
    echo "  ⚠️  Warning: Application still exists in /Applications"
else
    echo "  ✅ Application removed from /Applications"
fi

if pkgutil --pkg-info com.lars.ChargeLimiter.pkg.app >/dev/null 2>&1; then
    echo "  ⚠️  Warning: App package still in database"
else
    echo "  ✅ App package removed from database"
fi

if pkgutil --pkg-info com.lars.ChargeLimiter.pkg.helper >/dev/null 2>&1; then
    echo "  ⚠️  Warning: Helper package still in database"
else
    echo "  ✅ Helper package removed from database"
fi
echo ""
echo "🎉 Cleanup completed!"
echo ""
echo "📝 Summary:"
echo "  - System services stopped and removed"
echo "  - System files removed"
echo "  - Package database entries removed"
echo "  - Build artifacts cleaned"
echo "  - Temporary files removed"
echo ""
echo "💡 You can now run './build.sh package' to build a fresh package."
