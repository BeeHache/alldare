#!/bin/bash

# Exit immediately if a command exits with a non-zero status
set -e

# Help check
if [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
    echo "Usage: $0 [type] [target_id] [user_id]"
    echo "Description: Sends an internal like request for a post or comment as a spoofed user ID."
    echo "             If run without arguments, runs in interactive mode querying local databases."
    echo "Arguments:"
    echo "  type       - Type of entity to like: 'post' or 'comment'"
    echo "  target_id  - UUID of the target post or comment to be liked"
    echo "  user_id    - UUID of the user who is liking the entity"
    echo ""
    echo "Examples:"
    echo "  $0 post c7237ad7-1b03-4903-8898-bc4a8964d4b1 a33cfd61-3444-482a-a9a7-0f2c12bd8933"
    echo "  $0"
    exit 0
fi

# Determine if we run in interactive mode (no arguments provided)
if [ "$#" -eq 0 ]; then
    INTERACTIVE=true
elif [ "$#" -eq 3 ]; then
    INTERACTIVE=false
    TYPE=$(echo "$1" | tr '[:upper:]' '[:lower:]')
    TARGET_ID=$2
    USER_ID=$3
else
    echo "Error: Invalid number of parameters."
    echo "Usage: $0 [type] [target_id] [user_id]"
    echo "Run with -h or --help for details."
    exit 1
fi

# UUID validation regex
UUID_REGEX="^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"

# If in interactive mode, prompt the user for input
if [ "$INTERACTIVE" = true ]; then
    echo "=== Harborline Interactive Like Spoofing Tool ==="

    # Check if docker is running and contains the harborline-postgres container
    DB_ONLINE=false
    if docker ps --format '{{.Names}}' | grep -q "^harborline-postgres$"; then
        DB_ONLINE=true
    fi

    if [ "$DB_ONLINE" = false ]; then
        echo "Warning: 'harborline-postgres' container is not running."
        echo "Falling back to manual input."
        echo ""
    fi

    # 1. Select target type
    echo "Select target type:"
    echo "1) Post (Default)"
    echo "2) Comment"
    read -rp "Choice [1-2]: " type_choice
    if [ "$type_choice" = "2" ]; then
        TYPE="comment"
    else
        TYPE="post"
    fi
    echo ""

    # 2. Select User ID
    USER_ID=""
    if [ "$DB_ONLINE" = true ]; then
        echo "Fetching profiles from database..."
        # Query usernames and IDs
        PROFILES_RAW=$(docker exec -i harborline-postgres psql -U harborline_admin -d harborline_profiles -t -A -F "," -c "SELECT id, username FROM profiles ORDER BY username ASC LIMIT 15;")
        
        if [ -n "$PROFILES_RAW" ]; then
            # Load into an array
            mapfile -t profiles_arr <<< "$PROFILES_RAW"
            echo "Available Profiles:"
            for i in "${!profiles_arr[@]}"; do
                IFS=',' read -r uuid username <<< "${profiles_arr[$i]}"
                echo "$((i+1))) $username ($uuid)"
            done
            echo "$(( ${#profiles_arr[@]} + 1 ))) [Enter custom UUID]"
            
            read -rp "Select a user [1-$(( ${#profiles_arr[@]} + 1 ))]: " user_choice
            
            # Check if selection is valid index
            if [[ "$user_choice" =~ ^[0-9]+$ ]] && [ "$user_choice" -ge 1 ] && [ "$user_choice" -le "${#profiles_arr[@]}" ]; then
                IFS=',' read -r selected_uuid selected_username <<< "${profiles_arr[$((user_choice-1))]}"
                USER_ID=$selected_uuid
                echo "Selected User: $selected_username ($USER_ID)"
            fi
        else
            echo "No profiles found in database."
        fi
    fi

    # Fallback to manual user ID input if none selected
    if [ -z "$USER_ID" ]; then
        until [[ $USER_ID =~ $UUID_REGEX ]]; do
            read -rp "Enter User UUID: " USER_ID
            if [[ ! $USER_ID =~ $UUID_REGEX ]]; then
                echo "Error: Invalid UUID format."
            fi
        done
    fi
    echo ""

    # 3. Select Target ID
    TARGET_ID=""
    if [ "$DB_ONLINE" = true ]; then
        if [ "$TYPE" = "post" ]; then
            echo "Fetching posts from database..."
            POSTS_RAW=$(docker exec -i harborline-postgres psql -U harborline_admin -d harborline_posts -t -A -F "," -c "SELECT id, post_type, LEFT(REGEXP_REPLACE(COALESCE(content->>'caption', content->>'text', 'No text content'), '[\r\n]+', ' ', 'g'), 50) FROM posts ORDER BY created_at DESC LIMIT 15;")
            
            if [ -n "$POSTS_RAW" ]; then
                mapfile -t posts_arr <<< "$POSTS_RAW"
                echo "Recent Posts:"
                for i in "${!posts_arr[@]}"; do
                    IFS=',' read -r uuid ptype excerpt <<< "${posts_arr[$i]}"
                    echo "$((i+1))) [$ptype] $excerpt ($uuid)"
                done
                echo "$(( ${#posts_arr[@]} + 1 ))) [Enter custom UUID]"
                
                read -rp "Select a post [1-$(( ${#posts_arr[@]} + 1 ))]: " post_choice
                if [[ "$post_choice" =~ ^[0-9]+$ ]] && [ "$post_choice" -ge 1 ] && [ "$post_choice" -le "${#posts_arr[@]}" ]; then
                    IFS=',' read -r selected_uuid _ _ <<< "${posts_arr[$((post_choice-1))]}"
                    TARGET_ID=$selected_uuid
                    echo "Selected Post UUID: $TARGET_ID"
                fi
            else
                echo "No posts found in database."
            fi
        else
            echo "Fetching comments from database..."
            COMMENTS_RAW=$(docker exec -i harborline-postgres psql -U harborline_admin -d harborline_comments -t -A -F "," -c "SELECT id, LEFT(REGEXP_REPLACE(text, '[\r\n]+', ' ', 'g'), 50) FROM comments ORDER BY created_at DESC LIMIT 15;" 2>/dev/null || true)
            
            if [ -n "$COMMENTS_RAW" ]; then
                mapfile -t comments_arr <<< "$COMMENTS_RAW"
                echo "Recent Comments:"
                for i in "${!comments_arr[@]}"; do
                    IFS=',' read -r uuid excerpt <<< "${comments_arr[$i]}"
                    echo "$((i+1))) $excerpt ($uuid)"
                done
                echo "$(( ${#comments_arr[@]} + 1 ))) [Enter custom UUID]"
                
                read -rp "Select a comment [1-$(( ${#comments_arr[@]} + 1 ))]: " comment_choice
                if [[ "$comment_choice" =~ ^[0-9]+$ ]] && [ "$comment_choice" -ge 1 ] && [ "$comment_choice" -le "${#comments_arr[@]}" ]; then
                    IFS=',' read -r selected_uuid _ <<< "${comments_arr[$((comment_choice-1))]}"
                    TARGET_ID=$selected_uuid
                    echo "Selected Comment UUID: $TARGET_ID"
                fi
            else
                echo "No comments found or comments database is empty/unavailable."
            fi
        fi
    fi

    # Fallback to manual target ID input if none selected
    if [ -z "$TARGET_ID" ]; then
        until [[ $TARGET_ID =~ $UUID_REGEX ]]; do
            read -rp "Enter ${TYPE^} UUID: " TARGET_ID
            if [[ ! $TARGET_ID =~ $UUID_REGEX ]]; then
                echo "Error: Invalid UUID format."
            fi
        done
    fi
    echo ""

else
    # Non-interactive validation
    if [ "$TYPE" != "post" ] && [ "$TYPE" != "comment" ]; then
        echo "Error: Invalid target type '$TYPE'. Must be 'post' or 'comment'."
        exit 1
    fi

    if [[ ! $TARGET_ID =~ $UUID_REGEX ]]; then
        echo "Error: target_id must be a valid UUID string."
        exit 1
    fi

    if [[ ! $USER_ID =~ $UUID_REGEX ]]; then
        echo "Error: user_id must be a valid UUID string."
        exit 1
    fi
fi

# Set port and URL path based on type
if [ "$TYPE" = "post" ]; then
    property_name="posts"
    PORT=8080
    HOST="posts"
else
    property_name="comments"
    PORT=8086
    HOST="comments"
fi

URL="http://${HOST}:${PORT}/internal/api/v1/${property_name}/${TARGET_ID}/like?userId=${USER_ID}"

# Confirmation in interactive mode
if [ "$INTERACTIVE" = true ]; then
    echo "------------------------------------------------"
    echo "Ready to send internal like request:"
    echo "Target Type:  ${TYPE^}"
    echo "Target UUID:  ${TARGET_ID}"
    echo "User UUID:    ${USER_ID}"
    echo "Endpoint URL: ${URL} (Internal)"
    echo "------------------------------------------------"
    read -rp "Proceed? [y/N]: " confirm
    if [[ ! "$confirm" =~ ^[yY](es)?$ ]]; then
        echo "Aborted."
        exit 0
    fi
    echo ""
fi

echo "Triggering internal like on ${TYPE} [${TARGET_ID}] as user [${USER_ID}]..."

if docker ps --format '{{.Names}}' | grep -q "^harborline-gateway$"; then
    echo "Executing via Docker (harborline-gateway): curl -i -X POST \"$URL\""
    echo ""
    RESPONSE=$(docker exec -i harborline-gateway curl -i -s -w "\n%{http_code}" -X POST "$URL")
else
    LOCAL_URL="http://localhost:${PORT}/internal/api/v1/${property_name}/${TARGET_ID}/like?userId=${USER_ID}"
    echo "Warning: 'harborline-gateway' container is not running. Falling back to localhost."
    echo "Executing: curl -i -X POST \"$LOCAL_URL\""
    echo ""
    RESPONSE=$(curl -i -s -w "\n%{http_code}" -X POST "$LOCAL_URL")
fi

RESPONSE_CODE=$(echo "$RESPONSE" | tail -n1)
RAW_RESPONSE=$(echo "$RESPONSE" | sed '$d')

echo "--- HTTP Response ---"
echo "$RAW_RESPONSE"
echo "---------------------"
echo ""

if [ "$RESPONSE_CODE" -eq 200 ] || [ "$RESPONSE_CODE" -eq 201 ]; then
    echo "SUCCESS: ${TYPE^} like registered successfully."
else
    echo "FAILED: Request returned status code $RESPONSE_CODE."
    
    # Extract body from raw response
    RESPONSE_BODY=$(echo "$RAW_RESPONSE" | sed -e '1,/^\r*$/d')
    
    # Try parsing error message from JSON body using Python
    ERROR_MSG=$(echo "$RESPONSE_BODY" | python3 -c "import sys, json
try:
    data = json.load(sys.stdin)
    print(data.get('message') or data.get('error') or '')
except Exception:
    pass" 2>/dev/null)

    if [ -n "$ERROR_MSG" ]; then
        echo "Error message: $ERROR_MSG"
    elif [ -n "$RESPONSE_BODY" ]; then
        echo "Error body: $RESPONSE_BODY"
    fi
    exit 1
fi
