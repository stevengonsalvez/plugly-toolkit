#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = [
#     "python-dotenv",
#     "langfuse>=2.44.0,<3.0.0",
# ]
# ///

import argparse
import json
import os
import sys
from pathlib import Path
from datetime import datetime

from utils.bounded_event_log import append_event

try:
    from dotenv import load_dotenv
    load_dotenv()
except ImportError:
    pass  # dotenv is optional

# Langfuse integration (optional - no-op if not configured)
_langfuse_enabled = os.getenv('LANGFUSE_ENABLED', 'false').lower() == 'true'
if _langfuse_enabled:
    try:
        from utils.langfuse import get_tracer
    except ImportError:
        _langfuse_enabled = False
        get_tracer = lambda: None
else:
    get_tracer = lambda: None


def log_user_prompt(session_id, input_data):
    """Log user prompt to logs directory."""
    # Ensure logs directory exists
    log_dir = Path("logs")
    log_dir.mkdir(parents=True, exist_ok=True)
    log_file = log_dir / 'user_prompt_submit.jsonl'
    
    append_event(log_file, input_data)


def validate_prompt(prompt):
    """
    Validate the user prompt for security or policy violations.
    Returns tuple (is_valid, reason).
    """
    # Example validation rules (customize as needed)
    blocked_patterns = [
        # Add any patterns you want to block
        # Example: ('rm -rf /', 'Dangerous command detected'),
    ]
    
    prompt_lower = prompt.lower()
    
    for pattern, reason in blocked_patterns:
        if pattern.lower() in prompt_lower:
            return False, reason
    
    return True, None


def main():
    try:
        # Parse command line arguments
        parser = argparse.ArgumentParser()
        parser.add_argument('--validate', action='store_true', 
                          help='Enable prompt validation')
        parser.add_argument('--log-only', action='store_true',
                          help='Only log prompts, no validation or blocking')
        args = parser.parse_args()
        
        # Read JSON input from stdin
        input_data = json.loads(sys.stdin.read())
        
        # Extract session_id and prompt
        session_id = input_data.get('session_id', 'unknown')
        prompt = input_data.get('prompt', '')
        
        # Validate first so a logging failure (disk full) cannot skip it
        blocked_reason = None
        if args.validate and not args.log_only:
            is_valid, reason = validate_prompt(prompt)
            if not is_valid:
                blocked_reason = reason

        try:
            log_user_prompt(session_id, input_data)
        except Exception:
            pass

        # Log to Langfuse (no-op if not configured)
        tracer = get_tracer()
        if tracer:
            tracer.log_user_prompt(session_id, prompt)

        if blocked_reason is not None:
            # Exit code 2 blocks the prompt with error message
            print(f"Prompt blocked: {blocked_reason}", file=sys.stderr)
            sys.exit(2)
        
        # Add context information (optional)
        # You can print additional context that will be added to the prompt
        # Example: print(f"Current time: {datetime.now()}")
        
        # Success - prompt will be processed
        sys.exit(0)
        
    except json.JSONDecodeError:
        # Handle JSON decode errors gracefully
        sys.exit(0)
    except Exception:
        # Handle any other errors gracefully
        sys.exit(0)


if __name__ == '__main__':
    main()
