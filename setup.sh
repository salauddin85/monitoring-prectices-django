#!/bin/bash
# ─────────────────────────────────────────────
#  NewsPortal — Local Setup Script
#  Run: bash setup.sh
# ─────────────────────────────────────────────

set -e

echo ""
echo "========================================="
echo "  NewsPortal — Setup Starting"
echo "========================================="
echo ""

# 1. Create virtual environment
echo "[1/6] Creating virtual environment..."
python3 -m venv venv
source venv/bin/activate

# 2. Install dependencies
echo "[2/6] Installing dependencies..."
pip install --upgrade pip -q
pip install -r requirements.txt -q

# 3. Create .env file
echo "[3/6] Creating .env file..."
if [ ! -f .env ]; then
    cp .env.example .env
    echo "  .env file created. Edit it if needed."
else
    echo "  .env already exists, skipping."
fi

# 4. Run migrations
echo "[4/6] Running database migrations..."
python manage.py migrate

# 5. Load initial data
echo "[5/6] Loading initial sample data..."
python manage.py loaddata news/fixtures/initial_data.json

# 6. Create superuser
echo "[6/6] Creating superuser..."
echo ""
echo "  You will create an admin account now."
echo "  Username: admin | Password: admin1234 (auto)"
python manage.py shell -c "
from django.contrib.auth.models import User
if not User.objects.filter(username='admin').exists():
    User.objects.create_superuser('admin', 'admin@newsportal.com', 'admin1234')
    print('  Superuser created: admin / admin1234')
else:
    print('  Superuser already exists.')
"

echo ""
echo "========================================="
echo "  Setup Complete!"
echo "========================================="
echo ""
echo "  Start the server:"
echo "    source venv/bin/activate"
echo "    python manage.py runserver"
echo ""
echo "  Admin panel:  http://127.0.0.1:8000/admin/"
echo "  Username:     admin"
echo "  Password:     admin1234"
echo ""
echo "  API:          http://127.0.0.1:8000/api/"
echo "  Metrics:      http://127.0.0.1:8000/metrics"
echo ""
