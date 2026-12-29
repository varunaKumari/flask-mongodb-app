from datetime import datetime
import os

from flask import Flask, jsonify, request
from pymongo import MongoClient
from pymongo.errors import PyMongoError

app = Flask(__name__)

# use local MongoDB if the env var isn't set
mongodb_uri = os.environ.get("MONGODB_URI", "mongodb://localhost:27017/")

# connects on first query; fail after 5s instead of hanging
client = MongoClient(mongodb_uri, serverSelectionTimeoutMS=5000)

db = client["flask_db"]
collection = db["data"]


@app.route("/", methods=["GET"])
def index():
    return f"Welcome to the Flask app! The current time is: {datetime.now()}"


@app.route("/data", methods=["GET", "POST"])
def data():
    if request.method == "POST":
        payload = request.get_json(silent=True)
        if not isinstance(payload, dict):
            return jsonify({"error": "Request body must be a JSON object"}), 400
        try:
            collection.insert_one(payload)
            return jsonify({"status": "Data inserted"}), 201
        except PyMongoError as exc:
            return jsonify({"error": "Database error", "details": str(exc)}), 500

    try:
        # skip _id, ObjectId isn't JSON serializable
        records = list(collection.find({}, {"_id": 0}))
        return jsonify(records), 200
    except PyMongoError as exc:
        return jsonify({"error": "Database error", "details": str(exc)}), 500


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=5000)