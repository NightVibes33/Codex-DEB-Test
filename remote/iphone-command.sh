echo "=== IOSMCP RECON ==="
dpkg -l 2>/dev/null | grep -i mcp
for p in /var/jb /; do
  ls -la $p/Library/PreferenceBundles/ 2>/dev/null | grep -i mcp
done
B=$(ls -d /var/jb/Library/PreferenceBundles/*mcp*.bundle /Library/PreferenceBundles/*mcp*.bundle 2>/dev/null | head -1)
echo "bundle=$B"
find "$B" -maxdepth 2 2>/dev/null
echo "--- dpkg files ---"
dpkg -L com.witchan.ios-mcp 2>/dev/null | grep -v paddleocr | head -60
echo "=== END RECON ==="
